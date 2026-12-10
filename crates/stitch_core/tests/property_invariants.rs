use chrono::Utc;
use image::GrayImage;
use proptest::prelude::*;
use stitch_core::alignment::fine_match::overlap_geometry;
use stitch_core::project::reorder_sources;
use stitch_core::seam::find_seam;
use stitch_core::types::*;
use uuid::Uuid;

fn source(index: usize, width: u32, height: u32) -> SourceAsset {
    SourceAsset {
        id: Uuid::from_u128((index as u128) + 1),
        content_hash: format!("sha256:{:064x}", index + 1),
        local_path: format!("sources/{index}.png"),
        original_reference: Some(format!("capture-{index}")),
        captured_at_utc: Some(Utc::now()),
        width,
        height,
        orientation: 1,
        mime_type: "image/png".into(),
        source_platform: "property-test".into(),
    }
}

fn accepted_stitch(above: Uuid, below: Uuid, offset_x: i32, offset_y: i32) -> Stitch {
    Stitch {
        id: Uuid::from_u128(0x1000),
        above_source_id: above,
        below_source_id: below,
        alignment: AlignmentResult {
            offset_y,
            offset_x,
            confidence: 0.8,
            ambiguity: 0.1,
            overlap_height: 1,
            content_coverage: 0.7,
            fixed_overlay_coverage: 0.05,
            status: AlignmentStatus::Accepted,
        },
        seam_path: vec![(0.0, 0.0), (2.0, 1.0)],
        seam_origin: SeamOrigin::Auto,
        floating_masks: vec![MaskRegion {
            x: 1,
            y: 2,
            width: 3,
            height: 4,
            mask_type: MaskType::Ignore,
        }],
        manual_offset_adjustment: (-2, 3),
        manual_override: false,
        enabled: true,
    }
}

proptest! {
    #![proptest_config(ProptestConfig {
        cases: 96,
        max_shrink_iters: 2_000,
        .. ProptestConfig::default()
    })]

    #[test]
    fn signed_overlap_is_symmetric(
        above_width in 1u32..80,
        above_height in 1u32..80,
        below_width in 1u32..80,
        below_height in 1u32..80,
        offset_y in -100i32..100,
        offset_x in -100i32..100,
    ) {
        let above = GrayImage::new(above_width, above_height);
        let below = GrayImage::new(below_width, below_height);
        let forward = overlap_geometry(&above, &below, offset_y, offset_x);
        let reverse = overlap_geometry(&below, &above, -offset_y, -offset_x);

        prop_assert_eq!(
            forward.map(|geometry| (
                geometry.above_x,
                geometry.above_y,
                geometry.below_x,
                geometry.below_y,
                geometry.width,
                geometry.height,
            )),
            reverse.map(|geometry| (
                geometry.below_x,
                geometry.below_y,
                geometry.above_x,
                geometry.above_y,
                geometry.width,
                geometry.height,
            )),
        );
    }

    #[test]
    fn generated_seams_are_bounded_and_connected(
        width in 1usize..48,
        height in 1usize..48,
        costs in prop::collection::vec(0u16..=1_000, 1..2_304),
    ) {
        let costs = costs.into_iter().cycle().take(width * height).map(f64::from).collect::<Vec<_>>();
        let map = costs.chunks(width).map(|row| row.to_vec()).collect::<Vec<_>>();
        let seam = find_seam(&map);

        prop_assert_eq!(seam.len(), width);
        for (x, &(seam_x, seam_y)) in seam.iter().enumerate() {
            prop_assert_eq!(seam_x, x as f64);
            prop_assert!(seam_y.is_finite());
            prop_assert!((0.0..height as f64).contains(&seam_y));
        }
        prop_assert!(seam.windows(2).all(|points| (points[1].1 - points[0].1).abs() <= 1.0));
    }

    #[test]
    fn signed_placement_and_reorder_invariants_hold(
        dimensions in prop::collection::vec((1u32..128, 1u32..128), 3),
        offset_x in -120i32..120,
        offset_y in 1i32..120,
        horizontal in any::<bool>(),
    ) {
        let sources = dimensions.iter().enumerate().map(|(index, &(width, height))| source(index, width, height)).collect::<Vec<_>>();
        let mut document = ProjectDocument::empty();
        document.sources = sources.clone();
        document.composition_mode = if horizontal { CompositionMode::Horizontal } else { CompositionMode::SmartVertical };
        let mut stitch = accepted_stitch(sources[0].id, sources[1].id, offset_x, offset_y);
        stitch.alignment.overlap_height = sources[0].height.min(sources[1].height);
        document.stitches.push(stitch);
        document.rebuild_source_placements();

        let placements = document.resolved_source_placements();
        prop_assert_eq!(placements.len(), sources.len());
        prop_assert_eq!((placements[0].x, placements[0].y), (0, 0));
        for (placement, source) in placements.iter().zip(&sources) {
            prop_assert!(placement.x.checked_add(i64::from(source.width)).is_some());
            prop_assert!(placement.y.checked_add(i64::from(source.height)).is_some());
        }
        let bounds = document.canvas_bounds();
        prop_assert!(bounds.width > 0 && bounds.height > 0);
        for (placement, source) in placements.iter().zip(&sources) {
            prop_assert!(placement.x >= bounds.min_x);
            prop_assert!(placement.y >= bounds.min_y);
            prop_assert!(placement.x + i64::from(source.width) <= bounds.max_x);
            prop_assert!(placement.y + i64::from(source.height) <= bounds.max_y);
        }
        if horizontal {
            prop_assert_eq!(placements[1].x, i64::from(sources[0].width));
            prop_assert_eq!(placements[1].y, 0);
        } else {
            prop_assert_eq!(placements[1].x, i64::from(offset_x - 2));
            prop_assert_eq!(placements[1].y, i64::from(offset_y + 3));
        }

        let original_ids = document.sources.iter().map(|item| item.id).collect::<Vec<_>>();
        reorder_sources(&mut document, &[1, 2, 0]).expect("valid permutation");
        let reordered_ids = document.sources.iter().map(|item| item.id).collect::<Vec<_>>();
        prop_assert_eq!(reordered_ids, vec![original_ids[1], original_ids[2], original_ids[0]]);
        prop_assert!(!document.stitches[0].enabled);
        prop_assert_eq!(document.source_placements.len(), document.sources.len());
    }

    #[test]
    fn project_schema_round_trips_as_json(
        width in 1u32..256,
        height in 1u32..256,
        offset_x in -80i32..80,
        offset_y in 1i32..80,
        rotation in -360.0f64..360.0,
        opacity in 0.0f64..=1.0,
        stroke_width in 0.0f64..20.0,
        quality in 1u8..=100,
        format_kind in 0u8..5,
    ) {
        let above = source(0, width, height);
        let below = source(1, width, height);
        let mut document = ProjectDocument::empty();
        document.sources = vec![above.clone(), below.clone()];
        let mut stitch = accepted_stitch(above.id, below.id, offset_x, offset_y);
        stitch.alignment.overlap_height = height;
        document.stitches = vec![stitch];
        document.annotations = vec![Annotation {
            id: Uuid::from_u128(0x2000),
            annotation_type: AnnotationType::Arrow,
            geometry: AnnotationGeometry {
                x: 1.5,
                y: -2.0,
                width: 12.0,
                height: 8.0,
                points: Some(vec![(0.0, 0.0), (rotation, opacity)]),
                rotation,
            },
            style: AnnotationStyle {
                color: "#123456".into(),
                stroke_width,
                fill_color: Some("#abcdef".into()),
                font_size: Some(11.0),
                opacity,
            blur_radius: 4.0,
            pixelate_block_size: 8.0,
        },
            text: Some("property round trip".into()),
            z_order: -2,
            visible: true,
        }];
        document.export_settings = ExportSettings {
            format: match format_kind {
                0 => ExportFormat::Png,
                1 => ExportFormat::Jpeg(quality),
                2 => ExportFormat::Pdf,
                3 => ExportFormat::SlicedPng,
                _ => ExportFormat::Webp,
            },
            max_dimension: Some(width.max(height)),
            slice_height: Some(height),
            include_borders: format_kind % 2 == 0,
            flatten_annotations: true,
        };
        document.rebuild_source_placements();

        let value = serde_json::to_value(&document).expect("schema should serialize");
        let decoded: ProjectDocument = serde_json::from_value(value.clone()).expect("schema should deserialize");
        prop_assert_eq!(serde_json::to_value(decoded).expect("round-trip should serialize"), value);
    }
}
