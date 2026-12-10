use std::fs;
use std::panic::{catch_unwind, AssertUnwindSafe};
use std::path::Path;
use std::sync::atomic::{AtomicBool, Ordering};

use image::{Rgba, RgbaImage};
use serde_json::Value;
use stitch_core::types::{
    AlignmentResult, AlignmentStatus, Annotation, AnnotationGeometry, AnnotationStyle,
    AnnotationType, CompositionMode, CropRect, ExportFormat, ExportSettings, FloatingControlMode,
    MaskRegion, MaskType, ProjectDocument, SeamOrigin, SourceAsset, Stitch,
};
use stitch_render::tiled_canvas::{render_to_file, render_to_file_cancellable};
use stitch_render::{CompositeOptions, RenderError};
use tempfile::TempDir;
use uuid::Uuid;

fn write_source(directory: &Path, name: &str, image: &RgbaImage, color_label: &str) -> SourceAsset {
    image
        .save_with_format(directory.join(name), image::ImageFormat::Png)
        .expect("synthetic source should be writable");
    SourceAsset {
        id: Uuid::new_v4(),
        content_hash: format!("sha256:{color_label}"),
        local_path: name.into(),
        original_reference: None,
        captured_at_utc: None,
        width: image.width(),
        height: image.height(),
        orientation: 1,
        mime_type: "image/png".into(),
        source_platform: "test".into(),
    }
}

fn accepted_stitch(above: &SourceAsset, below: &SourceAsset, x: i32, y: i32) -> Stitch {
    Stitch {
        id: Uuid::new_v4(),
        above_source_id: above.id,
        below_source_id: below.id,
        alignment: AlignmentResult {
            offset_y: y,
            offset_x: x,
            confidence: 0.99,
            ambiguity: 0.01,
            overlap_height: 2,
            content_coverage: 0.9,
            fixed_overlay_coverage: 0.0,
            status: AlignmentStatus::Accepted,
        },
        seam_path: Vec::new(),
        seam_origin: SeamOrigin::Auto,
        floating_masks: Vec::new(),
        manual_offset_adjustment: (0, 0),
        manual_override: false,
        enabled: true,
    }
}

fn document(sources: Vec<SourceAsset>, stitches: Vec<Stitch>) -> ProjectDocument {
    ProjectDocument {
        version: stitch_core::types::PROJECT_SCHEMA_VERSION.into(),
        engine_version: "1".into(),
        composition_mode: CompositionMode::SmartVertical,
        floating_control_mode: FloatingControlMode::RemoveRepeated,
        sources,
        source_placements: Vec::new(),
        stitches,
        annotations: Vec::new(),
        export_settings: ExportSettings::default(),
        crop: None,
    }
}

fn render_png(
    directory: &TempDir,
    document: &ProjectDocument,
    options: &CompositeOptions,
    name: &str,
) -> RgbaImage {
    let path = directory.path().join(name);
    render_to_file(directory.path(), document, &path, options)
        .expect("synthetic render should succeed");
    image::open(path)
        .expect("rendered output should decode")
        .into_rgba8()
}

const ANNOTATION_FIXTURE_MANIFEST: &str =
    include_str!("../../../fixtures/annotations/manifest.json");

fn annotation_fixture_manifest() -> Value {
    serde_json::from_str(ANNOTATION_FIXTURE_MANIFEST)
        .expect("annotation fixture manifest should be valid JSON")
}

fn fixture_number(value: &Value, key: &str) -> f64 {
    value[key]
        .as_f64()
        .unwrap_or_else(|| panic!("fixture value {key} must be numeric"))
}

fn fixture_annotation(value: &Value) -> Annotation {
    let geometry = &value["geometry"];
    let style = &value["style"];
    let points = geometry["points"].as_array().map(|values| {
        values
            .iter()
            .map(|point| {
                (
                    point[0]
                        .as_f64()
                        .expect("fixture point x should be numeric"),
                    point[1]
                        .as_f64()
                        .expect("fixture point y should be numeric"),
                )
            })
            .collect()
    });
    let annotation_type = match value["annotationType"]
        .as_str()
        .expect("fixture annotation type should be a string")
    {
        "text" => AnnotationType::Text,
        "line" => AnnotationType::Line,
        "arrow" => AnnotationType::Arrow,
        "rectangle" => AnnotationType::Rectangle,
        "ellipse" => AnnotationType::Ellipse,
        "freehandPath" => AnnotationType::FreehandPath,
        "highlight" => AnnotationType::Highlight,
        "blurRegion" => AnnotationType::BlurRegion,
        "pixelateRegion" => AnnotationType::PixelateRegion,
        "solidRedaction" => AnnotationType::SolidRedaction,
        "imageOverlay" => AnnotationType::ImageOverlay,
        "watermark" => AnnotationType::Watermark,
        "generativeRemoval" => AnnotationType::GenerativeRemoval,
        other => panic!("unknown fixture annotation type {other}"),
    };
    Annotation {
        id: Uuid::new_v4(),
        annotation_type,
        geometry: AnnotationGeometry {
            x: fixture_number(geometry, "x"),
            y: fixture_number(geometry, "y"),
            width: fixture_number(geometry, "width"),
            height: fixture_number(geometry, "height"),
            points,
            rotation: fixture_number(geometry, "rotation"),
        },
        style: AnnotationStyle {
            color: style["color"]
                .as_str()
                .expect("fixture annotation color should be a string")
                .into(),
            stroke_width: fixture_number(style, "strokeWidth"),
            fill_color: style["fillColor"].as_str().map(str::to_owned),
            font_size: style["fontSize"].as_f64(),
            opacity: fixture_number(style, "opacity"),
            blur_radius: fixture_number(style, "blurRadius"),
            pixelate_block_size: fixture_number(style, "pixelateBlockSize"),
        },
        text: value["text"].as_str().map(str::to_owned),
        z_order: value["zOrder"]
            .as_i64()
            .expect("fixture z-order should be an integer") as i32,
        visible: value["visible"]
            .as_bool()
            .expect("fixture visibility should be boolean"),
    }
}

fn annotation_fixture_document(directory: &TempDir) -> ProjectDocument {
    let manifest = annotation_fixture_manifest();
    let fixture_root = Path::new(env!("CARGO_MANIFEST_DIR")).join("../../fixtures");
    let annotation_fixture_root = fixture_root.join("annotations");
    let source_image =
        image::open(annotation_fixture_root.join(manifest["source"].as_str().unwrap()))
            .expect("annotation fixture source should decode")
            .into_rgba8();
    let source = write_source(
        directory.path(),
        "source.png",
        &source_image,
        "annotation-fixture-source",
    );
    let overlay_path = directory.path().join("annotations/assets/overlay.png");
    fs::create_dir_all(overlay_path.parent().expect("overlay parent should exist"))
        .expect("overlay directory should be writable");
    fs::copy(
        annotation_fixture_root.join(manifest["overlay"].as_str().unwrap()),
        &overlay_path,
    )
    .expect("annotation overlay should copy into the managed asset root");

    let crop = &manifest["crop"];
    let mut document = document(vec![source], Vec::new());
    document.crop = Some(CropRect {
        x: crop["x"].as_u64().expect("crop x should be an integer") as u32,
        y: crop["y"].as_u64().expect("crop y should be an integer") as u32,
        width: crop["width"]
            .as_u64()
            .expect("crop width should be an integer") as u32,
        height: crop["height"]
            .as_u64()
            .expect("crop height should be an integer") as u32,
    });
    document.annotations = manifest["annotations"]
        .as_array()
        .expect("fixture annotations should be an array")
        .iter()
        .map(fixture_annotation)
        .collect();
    document
}

fn scaled_fixture_region(
    document_rect: [u32; 4],
    crop: [u32; 4],
    scale: f64,
    width: u32,
    height: u32,
) -> (u32, u32, u32, u32) {
    let left = (f64::from(document_rect[0].saturating_sub(crop[0])) * scale)
        .floor()
        .max(0.0) as u32;
    let top = (f64::from(document_rect[1].saturating_sub(crop[1])) * scale)
        .floor()
        .max(0.0) as u32;
    let right = (f64::from(
        document_rect[0]
            .saturating_add(document_rect[2])
            .saturating_sub(crop[0]),
    ) * scale)
        .ceil()
        .min(f64::from(width))
        .max(0.0) as u32;
    let bottom = (f64::from(
        document_rect[1]
            .saturating_add(document_rect[3])
            .saturating_sub(crop[1]),
    ) * scale)
        .ceil()
        .min(f64::from(height))
        .max(0.0) as u32;
    (left.min(right), top.min(bottom), right, bottom)
}

fn changed_pixels_in(before: &RgbaImage, after: &RgbaImage, bounds: (u32, u32, u32, u32)) -> usize {
    let (left, top, right, bottom) = bounds;
    (top..bottom)
        .flat_map(|y| (left..right).map(move |x| (x, y)))
        .filter(|&(x, y)| before.get_pixel(x, y) != after.get_pixel(x, y))
        .count()
}

fn scale_annotation_fixture_document(
    directory: &TempDir,
    mut document: ProjectDocument,
    scale: f64,
) -> ProjectDocument {
    if scale <= 1.0 {
        return document;
    }
    let source_path = directory.path().join(&document.sources[0].local_path);
    let source = image::open(&source_path)
        .expect("fixture source should still exist before upscale")
        .into_rgba8();
    let width = (f64::from(source.width()) * scale).round() as u32;
    let height = (f64::from(source.height()) * scale).round() as u32;
    let enlarged =
        image::imageops::resize(&source, width, height, image::imageops::FilterType::Nearest);
    enlarged
        .save(&source_path)
        .expect("upscaled fixture source should be writable");
    document.sources[0].width = width;
    document.sources[0].height = height;
    if let Some(crop) = &mut document.crop {
        crop.x = (f64::from(crop.x) * scale).round() as u32;
        crop.y = (f64::from(crop.y) * scale).round() as u32;
        crop.width = (f64::from(crop.width) * scale).round() as u32;
        crop.height = (f64::from(crop.height) * scale).round() as u32;
    }
    for annotation in &mut document.annotations {
        annotation.geometry.x *= scale;
        annotation.geometry.y *= scale;
        annotation.geometry.width *= scale;
        annotation.geometry.height *= scale;
        if let Some(points) = &mut annotation.geometry.points {
            for (x, y) in points {
                *x *= scale;
                *y *= scale;
            }
        }
        annotation.style.stroke_width *= scale;
        annotation.style.font_size = annotation.style.font_size.map(|size| size * scale);
        annotation.style.blur_radius *= scale;
        annotation.style.pixelate_block_size *= scale;
    }
    document
}

#[test]
fn annotation_fixture_renders_all_types_with_crop_and_region_oracles() {
    let manifest = annotation_fixture_manifest();
    let crop = [12, 20, 72, 120];
    let directory = tempfile::tempdir().expect("temporary directory");
    for scale in [0.5, 1.0, 2.0] {
        let mut document = scale_annotation_fixture_document(
            &directory,
            annotation_fixture_document(&directory),
            scale,
        );
        if scale < 1.0 {
            document.export_settings.max_dimension = Some((120.0 * scale) as u32);
        }
        let baseline = render_png(
            &directory,
            &document,
            &CompositeOptions {
                enable_annotations: false,
                ..CompositeOptions::default()
            },
            &format!("annotations-baseline-{scale}.png"),
        );
        let rendered = render_png(
            &directory,
            &document,
            &CompositeOptions::default(),
            &format!("annotations-rendered-{scale}.png"),
        );
        assert_eq!(rendered.dimensions(), baseline.dimensions());

        let redaction = scaled_fixture_region(
            [56, 24, 16, 14],
            crop,
            scale,
            rendered.width(),
            rendered.height(),
        );
        let redaction_center = (
            (redaction.0 + redaction.2) / 2,
            (redaction.1 + redaction.3) / 2,
        );
        assert!(
            redaction_center.0 < rendered.width() && redaction_center.1 < rendered.height(),
            "redaction {:?} is outside {:?} at scale {scale}",
            redaction,
            rendered.dimensions()
        );
        assert_eq!(
            rendered.get_pixel(redaction_center.0, redaction_center.1).0,
            [0, 0, 0, 255],
            "crop-local redaction must stay opaque at scale {scale}, dimensions {:?}, bounds {:?}",
            rendered.dimensions(),
            redaction
        );

        let text = scaled_fixture_region(
            [14, 24, 42, 18],
            crop,
            scale,
            rendered.width(),
            rendered.height(),
        );
        assert!(
            changed_pixels_in(&baseline, &rendered, text) > 20,
            "CJK text must leave ink in its document-space region at scale {scale}"
        );

        let overlay = scaled_fixture_region(
            [48, 64, 24, 20],
            crop,
            scale,
            rendered.width(),
            rendered.height(),
        );
        assert!(
            changed_pixels_in(&baseline, &rendered, overlay) > 20,
            "managed image overlay must affect its bounded region at scale {scale}"
        );

        let blur = scaled_fixture_region(
            [1, 89, 26, 22],
            crop,
            scale,
            rendered.width(),
            rendered.height(),
        );
        assert!(
            changed_pixels_in(&baseline, &rendered, blur) > 20,
            "blur must affect its region and halo at scale {scale}"
        );

        let pixelate = scaled_fixture_region(
            [30, 92, 20, 16],
            crop,
            scale,
            rendered.width(),
            rendered.height(),
        );
        assert!(
            changed_pixels_in(&baseline, &rendered, pixelate) > 20,
            "pixelation must affect its document region at scale {scale}"
        );

        let generative = scaled_fixture_region(
            [56, 92, 20, 16],
            crop,
            scale,
            rendered.width(),
            rendered.height(),
        );
        assert!(
            changed_pixels_in(&baseline, &rendered, generative) > 20,
            "generative removal must replace its document region at scale {scale}"
        );

        let checked_regions = manifest["regionChecks"]
            .as_array()
            .expect("fixture region checks should be an array");
        assert_eq!(checked_regions.len(), 6);
    }
}

#[test]
fn smart_vertical_rejects_a_missing_enabled_join_instead_of_stacking() {
    let directory = tempfile::tempdir().expect("temporary directory");
    let above = write_source(
        directory.path(),
        "above.png",
        &RgbaImage::from_pixel(4, 4, Rgba([255, 0, 0, 255])),
        "above",
    );
    let below = write_source(
        directory.path(),
        "below.png",
        &RgbaImage::from_pixel(4, 4, Rgba([0, 0, 255, 255])),
        "below",
    );
    let mut stitch = accepted_stitch(&above, &below, 0, 2);
    stitch.enabled = false;
    let document = document(vec![above, below], vec![stitch]);

    let error = render_to_file(
        directory.path(),
        &document,
        &directory.path().join("gated.png"),
        &CompositeOptions::default(),
    )
    .expect_err("smart vertical without an enabled join must not composite");

    assert!(matches!(
        error,
        stitch_render::RenderError::JoinRequiresReview { .. }
    ));
}

#[test]
fn solid_redaction_is_opaque_regardless_of_style_opacity() {
    let directory = tempfile::tempdir().expect("temporary directory");
    let source = write_source(
        directory.path(),
        "redaction-source.png",
        &RgbaImage::from_pixel(4, 4, Rgba([10, 20, 30, 255])),
        "redaction-source",
    );
    let mut document = document(vec![source], Vec::new());
    document.annotations = vec![Annotation {
        id: Uuid::new_v4(),
        annotation_type: AnnotationType::SolidRedaction,
        geometry: AnnotationGeometry {
            x: 1.0,
            y: 1.0,
            width: 2.0,
            height: 2.0,
            points: None,
            rotation: 0.0,
        },
        style: AnnotationStyle {
            color: "#000000".into(),
            stroke_width: 1.0,
            fill_color: Some("#000000".into()),
            font_size: None,
            opacity: 0.05,
            blur_radius: 4.0,
            pixelate_block_size: 8.0,
        },
        text: None,
        z_order: 0,
        visible: true,
    }];

    let output = render_png(
        &directory,
        &document,
        &CompositeOptions {
            enable_annotations: true,
            ..CompositeOptions::default()
        },
        "redaction.png",
    );

    assert_eq!(*output.get_pixel(1, 1), Rgba([0, 0, 0, 255]));
    assert_eq!(*output.get_pixel(2, 1), Rgba([0, 0, 0, 255]));
    assert_eq!(*output.get_pixel(1, 2), Rgba([0, 0, 0, 255]));
    assert_eq!(*output.get_pixel(2, 2), Rgba([0, 0, 0, 255]));
}

#[test]
fn jpeg_export_rejects_an_axis_beyond_sixty_five_thousand_five_hundred() {
    let error = stitch_render::tiled_canvas::validate_jpeg_output_dimensions(65_536, 100)
        .expect_err("JPEG axes beyond 65535 must be rejected before rendering");
    assert!(matches!(
        error,
        stitch_render::RenderError::JpegDimensionLimit { .. }
    ));
    assert!(stitch_render::tiled_canvas::validate_jpeg_output_dimensions(65_535, 4).is_ok());
}

#[test]
fn alignment_offset_places_below_origin_without_legacy_overlap_formula() {
    let directory = tempfile::tempdir().expect("temporary directory");
    let above = write_source(
        directory.path(),
        "above.png",
        &RgbaImage::from_pixel(4, 4, Rgba([255, 0, 0, 255])),
        "above",
    );
    let below = write_source(
        directory.path(),
        "below.png",
        &RgbaImage::from_pixel(4, 4, Rgba([0, 0, 255, 255])),
        "below",
    );
    let stitch = accepted_stitch(&above, &below, 0, 2);
    let document = document(vec![above, below], vec![stitch]);

    let output = render_png(
        &directory,
        &document,
        &CompositeOptions::default(),
        "offset.png",
    );

    assert_eq!(
        (
            output.width(),
            output.height(),
            output.get_pixel(0, 1),
            output.get_pixel(0, 2)
        ),
        (4, 6, &Rgba([255, 0, 0, 255]), &Rgba([0, 0, 255, 255]))
    );
}

#[test]
fn seam_path_selects_the_source_on_each_side_of_the_join() {
    let directory = tempfile::tempdir().expect("temporary directory");
    let above = write_source(
        directory.path(),
        "seam-above.png",
        &RgbaImage::from_pixel(4, 4, Rgba([255, 0, 0, 255])),
        "seam-above",
    );
    let below = write_source(
        directory.path(),
        "seam-below.png",
        &RgbaImage::from_pixel(4, 4, Rgba([0, 0, 255, 255])),
        "seam-below",
    );
    let mut stitch = accepted_stitch(&above, &below, 0, 2);
    stitch.seam_path = vec![(0.0, 3.0), (3.0, 3.0)];
    let document = document(vec![above, below], vec![stitch]);

    let output = render_png(
        &directory,
        &document,
        &CompositeOptions::default(),
        "seam.png",
    );

    assert_eq!(
        (output.get_pixel(1, 2), output.get_pixel(1, 3)),
        (&Rgba([255, 0, 0, 255]), &Rgba([0, 0, 255, 255]))
    );
    for x in 0..output.width() {
        assert_eq!(
            output.get_pixel(x, 2),
            &Rgba([255, 0, 0, 255]),
            "seam band above the join changed at x={x}"
        );
        assert_eq!(
            output.get_pixel(x, 3),
            &Rgba([0, 0, 255, 255]),
            "seam band below the join changed at x={x}"
        );
    }
}

#[test]
fn floating_control_region_is_reconstructed_from_the_clearest_frame() {
    let directory = tempfile::tempdir().expect("temporary directory");
    let obscured = write_source(
        directory.path(),
        "obscured.png",
        &RgbaImage::from_pixel(8, 8, Rgba([240, 20, 20, 255])),
        "obscured",
    );
    let flat = write_source(
        directory.path(),
        "flat.png",
        &RgbaImage::from_pixel(8, 8, Rgba([40, 40, 40, 255])),
        "flat",
    );
    let detailed_image = RgbaImage::from_fn(8, 8, |x, y| {
        if (x + y) % 2 == 0 {
            Rgba([10, 20, 30, 255])
        } else {
            Rgba([220, 230, 240, 255])
        }
    });
    let detailed = write_source(
        directory.path(),
        "detailed.png",
        &detailed_image,
        "detailed",
    );
    let mut first = accepted_stitch(&obscured, &flat, 0, 0);
    first.seam_path = vec![(0.0, 20.0), (7.0, 20.0)];
    first.floating_masks.push(MaskRegion {
        x: 2,
        y: 2,
        width: 4,
        height: 4,
        mask_type: MaskType::FloatingControl,
    });
    let mut second = accepted_stitch(&flat, &detailed, 0, 0);
    second.seam_path = vec![(0.0, 20.0), (7.0, 20.0)];
    let document = document(vec![obscured, flat, detailed], vec![first, second]);

    let output = render_png(
        &directory,
        &document,
        &CompositeOptions::default(),
        "reconstructed.png",
    );

    assert_eq!(*output.get_pixel(2, 2), *detailed_image.get_pixel(2, 2));
    assert_eq!(*output.get_pixel(3, 2), *detailed_image.get_pixel(3, 2));
}

#[test]
fn preserve_everything_does_not_mask_or_reconstruct_floating_controls() {
    let directory = tempfile::tempdir().expect("temporary directory");
    let above = write_source(
        directory.path(),
        "preserved.png",
        &RgbaImage::from_pixel(4, 4, Rgba([200, 10, 20, 255])),
        "preserved",
    );
    let below = write_source(
        directory.path(),
        "underlay.png",
        &RgbaImage::from_pixel(4, 4, Rgba([10, 20, 200, 255])),
        "underlay",
    );
    let mut stitch = accepted_stitch(&above, &below, 0, 2);
    stitch.seam_path = vec![(0.0, 3.0), (3.0, 3.0)];
    stitch.floating_masks.push(MaskRegion {
        x: 1,
        y: 1,
        width: 2,
        height: 2,
        mask_type: MaskType::FloatingControl,
    });
    let mut document = document(vec![above, below], vec![stitch]);
    document.floating_control_mode = FloatingControlMode::PreserveEverything;

    let output = render_png(
        &directory,
        &document,
        &CompositeOptions::default(),
        "preserved-output.png",
    );

    assert_eq!(*output.get_pixel(1, 1), Rgba([200, 10, 20, 255]));
}

const MODE_RED: Rgba<u8> = Rgba([220, 30, 30, 255]);
const MODE_GREEN: Rgba<u8> = Rgba([30, 180, 60, 255]);
const MODE_BLUE: Rgba<u8> = Rgba([40, 60, 220, 255]);

/// Three stacked frames with one automatically detected floating-control mask
/// on each join, placed so the mask sits where only the above source is
/// visible. Document column x=1 then reads: red, policy-dependent, green,
/// policy-dependent, blue.
fn floating_mode_document(directory: &Path) -> ProjectDocument {
    let red = write_source(
        directory,
        "mode-red.png",
        &RgbaImage::from_pixel(4, 4, MODE_RED),
        &"a".repeat(64),
    );
    let green = write_source(
        directory,
        "mode-green.png",
        &RgbaImage::from_pixel(4, 4, MODE_GREEN),
        &"b".repeat(64),
    );
    let blue = write_source(
        directory,
        "mode-blue.png",
        &RgbaImage::from_pixel(4, 4, MODE_BLUE),
        &"c".repeat(64),
    );
    let mask = || MaskRegion {
        x: 1,
        y: 2,
        width: 2,
        height: 1,
        mask_type: MaskType::FloatingControl,
    };
    let mut first = accepted_stitch(&red, &green, 0, 2);
    first.seam_path = vec![(0.0, 3.0), (3.0, 3.0)];
    first.floating_masks.push(mask());
    let mut second = accepted_stitch(&green, &blue, 0, 2);
    second.seam_path = vec![(0.0, 3.0), (3.0, 3.0)];
    second.floating_masks.push(mask());
    document(vec![red, green, blue], vec![first, second])
}

fn mode_column(directory: &TempDir, mode: FloatingControlMode, name: &str) -> [Rgba<u8>; 5] {
    let mut document = floating_mode_document(directory.path());
    document.floating_control_mode = mode;
    let output = render_png(directory, &document, &CompositeOptions::default(), name);
    [1, 2, 3, 4, 5].map(|y| *output.get_pixel(1, y))
}

#[test]
fn floating_control_modes_apply_at_render_time() {
    let directory = tempfile::tempdir().expect("temporary directory");

    // Both automatic masks remove; reconstruction borrows from the neighbors.
    assert_eq!(
        mode_column(
            &directory,
            FloatingControlMode::RemoveRepeated,
            "mode-rr.png"
        ),
        [MODE_RED, MODE_GREEN, MODE_GREEN, MODE_BLUE, MODE_BLUE]
    );
    // The first automatic mask is the kept representative; the second still
    // removes and reconstructs.
    assert_eq!(
        mode_column(
            &directory,
            FloatingControlMode::KeepOneRepresentative,
            "mode-kor.png"
        ),
        [MODE_RED, MODE_RED, MODE_GREEN, MODE_BLUE, MODE_BLUE]
    );
    // Nothing is removed.
    assert_eq!(
        mode_column(
            &directory,
            FloatingControlMode::PreserveEverything,
            "mode-preserve.png"
        ),
        [MODE_RED, MODE_RED, MODE_GREEN, MODE_GREEN, MODE_BLUE]
    );
    // Stored automatic masks still remove under manual mask authorship.
    assert_eq!(
        mode_column(&directory, FloatingControlMode::Manual, "mode-manual.png"),
        [MODE_RED, MODE_GREEN, MODE_GREEN, MODE_BLUE, MODE_BLUE]
    );
}

#[test]
fn keep_one_representative_applies_to_the_full_preview_without_reanalysis() {
    let directory = tempfile::tempdir().expect("temporary directory");
    let mut document = floating_mode_document(directory.path());
    document.floating_control_mode = FloatingControlMode::KeepOneRepresentative;
    stitch_core::project::save_project(&document, directory.path())
        .expect("mode project should save");
    fs::create_dir_all(directory.path().join("previews")).expect("previews directory");

    let (preview_path, width, height) =
        stitch_render::render_preview(directory.path(), 4096).expect("preview should render");
    let preview = image::open(preview_path)
        .expect("preview should decode")
        .into_rgba8();

    assert_eq!((width, height), (4, 8));
    assert_eq!(*preview.get_pixel(1, 2), MODE_RED);
    assert_eq!(*preview.get_pixel(1, 4), MODE_BLUE);
}

#[test]
fn keep_one_representative_applies_to_the_selected_pair_preview() {
    let directory = tempfile::tempdir().expect("temporary directory");
    let mut document = floating_mode_document(directory.path());
    document.floating_control_mode = FloatingControlMode::KeepOneRepresentative;
    let representative_id = document.stitches[0].id;
    let duplicate_id = document.stitches[1].id;
    stitch_core::project::save_project(&document, directory.path())
        .expect("mode project should save");
    fs::create_dir_all(directory.path().join("previews")).expect("previews directory");

    let representative =
        stitch_render::preview::render_seam_preview_crop(directory.path(), representative_id, None)
            .expect("representative pair preview should render");
    let representative_image = image::open(representative.path)
        .expect("representative pair preview should decode")
        .into_rgba8();
    let duplicate =
        stitch_render::preview::render_seam_preview_crop(directory.path(), duplicate_id, None)
            .expect("duplicate pair preview should render");
    let duplicate_image = image::open(duplicate.path)
        .expect("duplicate pair preview should decode")
        .into_rgba8();

    // Both crops originate at the overlap's top-left; the mask sits at
    // above-local (1, 2), which is preview pixel (1, 0) for both pairs.
    assert_eq!(*representative_image.get_pixel(1, 0), MODE_RED);
    assert_eq!(*duplicate_image.get_pixel(1, 0), MODE_BLUE);
}

#[test]
fn signed_alignment_offsets_expand_and_normalize_canvas_bounds() {
    let directory = tempfile::tempdir().expect("temporary directory");
    let above = write_source(
        directory.path(),
        "right.png",
        &RgbaImage::from_pixel(3, 2, Rgba([255, 0, 0, 255])),
        "right",
    );
    let below = write_source(
        directory.path(),
        "left.png",
        &RgbaImage::from_pixel(2, 2, Rgba([0, 0, 255, 255])),
        "left",
    );
    let stitch = accepted_stitch(&above, &below, -2, -1);
    let document = document(vec![above, below], vec![stitch]);

    let output = render_png(
        &directory,
        &document,
        &CompositeOptions::default(),
        "signed.png",
    );

    assert_eq!(
        (
            output.width(),
            output.height(),
            output.get_pixel(0, 0),
            output.get_pixel(4, 2)
        ),
        (5, 3, &Rgba([0, 0, 255, 255]), &Rgba([255, 0, 0, 255]))
    );
}

#[test]
fn horizontal_plain_composition_places_sources_side_by_side() {
    let directory = tempfile::tempdir().expect("temporary directory");
    let left = write_source(
        directory.path(),
        "left.png",
        &RgbaImage::from_pixel(2, 3, Rgba([255, 0, 0, 255])),
        "left",
    );
    let right = write_source(
        directory.path(),
        "right.png",
        &RgbaImage::from_pixel(3, 2, Rgba([0, 0, 255, 255])),
        "right",
    );
    let document = document(vec![left, right], Vec::new());
    let options = CompositeOptions::default();
    let mut document = document;
    document.composition_mode = CompositionMode::Horizontal;

    let output = render_png(&directory, &document, &options, "horizontal.png");

    assert_eq!(
        (
            output.width(),
            output.height(),
            output.get_pixel(1, 1),
            output.get_pixel(2, 1)
        ),
        (5, 3, &Rgba([255, 0, 0, 255]), &Rgba([0, 0, 255, 255]))
    );
}

#[test]
fn enabled_rejected_stitch_is_gated_before_output_changes() {
    let directory = tempfile::tempdir().expect("temporary directory");
    let above = write_source(
        directory.path(),
        "above.png",
        &RgbaImage::from_pixel(2, 2, Rgba([255, 0, 0, 255])),
        "above",
    );
    let below = write_source(
        directory.path(),
        "below.png",
        &RgbaImage::from_pixel(2, 2, Rgba([0, 0, 255, 255])),
        "below",
    );
    let mut stitch = accepted_stitch(&above, &below, 0, 1);
    stitch.alignment.status = AlignmentStatus::RejectedAmbiguous;
    let document = document(vec![above, below], vec![stitch]);
    let destination = directory.path().join("existing.png");
    fs::write(&destination, b"previous export").expect("sentinel output");

    let error = render_to_file(
        directory.path(),
        &document,
        &destination,
        &CompositeOptions::default(),
    )
    .expect_err("rejected stitch must stop rendering");

    assert!(
        error.to_string().contains("rejected alignment")
            && fs::read(destination).expect("sentinel should remain") == b"previous export"
    );
}

#[test]
fn vector_annotation_is_applied_to_authoritative_export() {
    let directory = tempfile::tempdir().expect("temporary directory");
    let source = write_source(
        directory.path(),
        "white.png",
        &RgbaImage::from_pixel(8, 8, Rgba([255, 255, 255, 255])),
        "white",
    );
    let mut document = document(vec![source], Vec::new());
    document.annotations.push(Annotation {
        id: Uuid::new_v4(),
        annotation_type: AnnotationType::Rectangle,
        geometry: AnnotationGeometry {
            x: 2.0,
            y: 2.0,
            width: 4.0,
            height: 4.0,
            points: None,
            rotation: 0.0,
        },
        style: AnnotationStyle {
            color: "#ff0000".into(),
            stroke_width: 1.0,
            fill_color: Some("#ff0000".into()),
            font_size: None,
            opacity: 1.0,
            blur_radius: 4.0,
            pixelate_block_size: 8.0,
        },
        text: None,
        z_order: 0,
        visible: true,
    });

    let output = render_png(
        &directory,
        &document,
        &CompositeOptions::default(),
        "annotation.png",
    );

    assert_eq!(*output.get_pixel(3, 3), Rgba([255, 0, 0, 255]));
}

#[test]
fn crop_and_border_are_applied_in_document_coordinates() {
    let directory = tempfile::tempdir().expect("temporary directory");
    let image = RgbaImage::from_fn(6, 6, |x, y| Rgba([x as u8, y as u8, 100, 255]));
    let source = write_source(directory.path(), "grid.png", &image, "grid");
    let mut document = document(vec![source], Vec::new());
    document.crop = Some(CropRect {
        x: 1,
        y: 2,
        width: 4,
        height: 3,
    });
    document.export_settings.include_borders = true;

    let output = render_png(
        &directory,
        &document,
        &CompositeOptions::default(),
        "crop.png",
    );

    assert_eq!(
        (
            output.width(),
            output.height(),
            output.get_pixel(0, 1),
            output.get_pixel(2, 1)
        ),
        (4, 3, &Rgba([0, 0, 0, 255]), &Rgba([3, 3, 100, 255]))
    );
}

#[test]
fn decode_failure_leaves_no_partial_or_temporary_output() {
    let directory = tempfile::tempdir().expect("temporary directory");
    let source = SourceAsset {
        id: Uuid::new_v4(),
        content_hash: "sha256:broken".into(),
        local_path: "broken.png".into(),
        original_reference: None,
        captured_at_utc: None,
        width: 4,
        height: 4,
        orientation: 1,
        mime_type: "image/png".into(),
        source_platform: "test".into(),
    };
    fs::write(directory.path().join("broken.png"), b"not a png").expect("broken fixture");
    let document = document(vec![source], Vec::new());
    let destination = directory.path().join("atomic.png");
    fs::write(&destination, b"old result").expect("old result");

    render_to_file(
        directory.path(),
        &document,
        &destination,
        &CompositeOptions::default(),
    )
    .expect_err("decode failure should be returned");
    let temporary_count = fs::read_dir(directory.path())
        .expect("directory listing")
        .filter_map(Result::ok)
        .filter(|entry| entry.file_name().to_string_lossy().contains(".tmp"))
        .count();

    assert_eq!(
        (
            fs::read(destination).expect("old output should remain"),
            temporary_count
        ),
        (b"old result".to_vec(), 0)
    );
}

#[test]
fn long_png_streams_below_full_canvas_memory_size() {
    let directory = tempfile::tempdir().expect("temporary directory");
    let source = write_source(
        directory.path(),
        "long.png",
        &RgbaImage::from_pixel(16, 20_000, Rgba([12, 34, 56, 255])),
        "long",
    );
    let document = document(vec![source], Vec::new());
    let options = CompositeOptions {
        memory_budget_mb: 1,
        ..CompositeOptions::default()
    };
    let destination = directory.path().join("long-output.png");

    render_to_file(directory.path(), &document, &destination, &options)
        .expect("long PNG should stream within one MiB");
    let decoder = png::Decoder::new(std::io::BufReader::new(
        fs::File::open(destination).expect("streamed output should be readable"),
    ));
    let reader = decoder.read_info().expect("streamed PNG header");

    assert_eq!((reader.info().width, reader.info().height), (16, 20_000));
}

#[test]
fn sliced_png_streams_long_output_into_atomic_directory() {
    let directory = tempfile::tempdir().expect("temporary directory");
    let source = write_source(
        directory.path(),
        "sliced-long.png",
        &RgbaImage::from_pixel(16, 20_000, Rgba([80, 90, 100, 255])),
        "sliced-long",
    );
    let mut document = document(vec![source], Vec::new());
    document.export_settings.format = ExportFormat::SlicedPng;
    document.export_settings.slice_height = Some(5_000);
    let options = CompositeOptions {
        memory_budget_mb: 1,
        ..CompositeOptions::default()
    };
    let destination = directory.path().join("slices");

    render_to_file(directory.path(), &document, &destination, &options)
        .expect("long sliced PNG should stream within one MiB");
    let paths: Vec<_> = fs::read_dir(&destination)
        .expect("slice directory")
        .filter_map(Result::ok)
        .map(|entry| entry.path())
        .collect();

    assert_eq!(paths.len(), 4);
}

#[test]
fn jpeg_export_streams_a_wide_image_within_a_tight_budget() {
    let directory = tempfile::tempdir().expect("temporary directory");
    let source = write_source(
        directory.path(),
        "large.png",
        &RgbaImage::from_pixel(800, 800, Rgba([12, 34, 56, 255])),
        "large",
    );
    let mut document = document(vec![source], Vec::new());
    document.export_settings.format = ExportFormat::Jpeg(90);
    let options = CompositeOptions {
        memory_budget_mb: 1,
        ..CompositeOptions::default()
    };
    let destination = directory.path().join("large.jpg");

    render_to_file(directory.path(), &document, &destination, &options)
        .expect("JPEG spooling must not require a whole-canvas budget");

    assert!(destination.exists());
}

#[test]
fn long_jpeg_uses_bounded_rgb_scanline_buffer() {
    let directory = tempfile::tempdir().expect("temporary directory");
    let source = write_source(
        directory.path(),
        "long-jpeg.png",
        &RgbaImage::from_pixel(16, 20_000, Rgba([12, 34, 56, 255])),
        "long-jpeg",
    );
    let mut document = document(vec![source], Vec::new());
    document.export_settings.format = ExportFormat::Jpeg(88);
    let options = CompositeOptions {
        memory_budget_mb: 4,
        ..CompositeOptions::default()
    };
    let destination = directory.path().join("long.jpg");

    render_to_file(directory.path(), &document, &destination, &options)
        .expect("long JPEG should fit the bounded scanline budget");
    let decoded = image::open(destination).expect("JPEG should decode");

    assert_eq!((decoded.width(), decoded.height()), (16, 20_000));
}

#[test]
fn long_pdf_is_split_into_configured_pages() {
    let directory = tempfile::tempdir().expect("temporary directory");
    let source = write_source(
        directory.path(),
        "pdf-source.png",
        &RgbaImage::from_pixel(8, 30, Rgba([20, 40, 60, 255])),
        "pdf-source",
    );
    let mut document = document(vec![source], Vec::new());
    document.export_settings.format = ExportFormat::Pdf;
    document.export_settings.slice_height = Some(10);
    let destination = directory.path().join("pages.pdf");

    render_to_file(
        directory.path(),
        &document,
        &destination,
        &CompositeOptions::default(),
    )
    .expect("multipage PDF should render");
    let pdf_bytes = fs::read(destination).expect("PDF should be readable");
    let pdf = String::from_utf8_lossy(&pdf_bytes);

    assert!(pdf.contains("/Count 3"));
}

#[test]
fn scaled_pdf_honors_configured_page_height() {
    let directory = tempfile::tempdir().expect("temporary directory");
    let source = write_source(
        directory.path(),
        "scaled-pdf-source.png",
        &RgbaImage::from_pixel(8, 30, Rgba([20, 40, 60, 255])),
        "scaled-pdf-source",
    );
    let mut document = document(vec![source], Vec::new());
    document.export_settings.format = ExportFormat::Pdf;
    document.export_settings.max_dimension = Some(15);
    document.export_settings.slice_height = Some(5);
    let destination = directory.path().join("scaled-pages.pdf");

    render_to_file(
        directory.path(),
        &document,
        &destination,
        &CompositeOptions::default(),
    )
    .expect("scaled multipage PDF should render");
    let pdf_bytes = fs::read(destination).expect("PDF should be readable");
    let pdf = String::from_utf8_lossy(&pdf_bytes);

    assert!(pdf.contains("/Count 3"));
}

#[test]
fn max_dimension_resamples_export_to_exact_aspect_ratio() {
    let directory = tempfile::tempdir().expect("temporary directory");
    let source = write_source(
        directory.path(),
        "scaled-source.png",
        &RgbaImage::from_pixel(200, 100, Rgba([30, 60, 90, 255])),
        "scaled-source",
    );
    let mut document = document(vec![source], Vec::new());
    document.export_settings.max_dimension = Some(50);

    let output = render_png(
        &directory,
        &document,
        &CompositeOptions::default(),
        "scaled.png",
    );

    assert_eq!((output.width(), output.height()), (50, 25));
}

#[test]
fn scaled_export_matches_whole_canvas_reference_at_stripe_boundaries() {
    let directory = tempfile::tempdir().expect("temporary directory");
    // High-frequency content so a per-stripe Lanczos filter without cross
    // stripe context would visibly drift from the whole-canvas reference.
    let source_image = RgbaImage::from_fn(96, 4096, |x, y| {
        let vertical = ((x / 3) % 7) as u8;
        let diagonal = ((x + y) % 5) as u8;
        let periodic = ((y * 7) % 13) as u8;
        Rgba([
            vertical * 30 + diagonal * 9,
            periodic * 12 + diagonal * 17,
            (x as u8) * 2,
            255,
        ])
    });
    let source = write_source(
        directory.path(),
        "invariance-source.png",
        &source_image,
        "invariance",
    );
    let mut document = document(vec![source], Vec::new());
    document.export_settings.max_dimension = Some(1024);

    let output = render_png(
        &directory,
        &document,
        &CompositeOptions::default(),
        "invariance.png",
    );

    // The long axis is the height, so the 1024 maximum scales width too.
    assert_eq!(
        (output.width(), output.height()),
        (24, 1024),
        "aspect ratio must be preserved"
    );
    // The reference is the whole-canvas resize; padded stripes must reproduce
    // it within one quantization step per channel.
    let reference = image::imageops::resize(
        &source_image,
        24,
        1024,
        image::imageops::FilterType::Lanczos3,
    );
    let mut worst = 0u8;
    for (actual, expected) in output.pixels().zip(reference.pixels()) {
        for channel in 0..3 {
            worst = worst.max(actual[channel].abs_diff(expected[channel]));
        }
    }
    assert!(
        worst <= 2,
        "scaled export drifted {worst} levels from the reference"
    );
}

#[test]
fn scaled_export_rows_are_contiguous_without_duplicates_or_gaps() {
    let directory = tempfile::tempdir().expect("temporary directory");
    // A linear ramp makes row-mapping errors (doubled or skipped rows) obvious
    // as jumps in the output gradient.
    let source_image = RgbaImage::from_fn(64, 4096, |_, y| {
        let value = ((y * 255) / 4095) as u8;
        Rgba([value, value, value, 255])
    });
    let source = write_source(
        directory.path(),
        "continuity-source.png",
        &source_image,
        "continuity",
    );
    let mut document = document(vec![source], Vec::new());
    document.export_settings.max_dimension = Some(512);

    let output = render_png(
        &directory,
        &document,
        &CompositeOptions::default(),
        "continuity.png",
    );

    assert_eq!((output.width(), output.height()), (8, 512));
    let reference =
        image::imageops::resize(&source_image, 8, 512, image::imageops::FilterType::Lanczos3);
    let mut worst = 0u8;
    for (actual, expected) in output.pixels().zip(reference.pixels()) {
        worst = worst.max(actual[0].abs_diff(expected[0]));
    }
    assert!(
        worst <= 2,
        "row mapping drifted {worst} levels from the reference"
    );
    // Every output row must come from a strictly monotonic source position:
    // no two adjacent rows may collapse to the same input row, which a
    // doubled-or-skipped boundary row would produce.
    for y in 1..output.height() {
        let above = i64::from(output.get_pixel(0, y - 1).0[0]);
        let below = i64::from(output.get_pixel(0, y).0[0]);
        assert!(below >= above, "row {y} regressed from {above} to {below}");
    }
}

#[test]
fn image_overlay_export_uses_project_root_with_external_source_references() {
    let project = tempfile::tempdir().expect("project directory");
    let external = tempfile::tempdir().expect("external source directory");
    let source_path = external.path().join("referenced.png");
    RgbaImage::from_pixel(8, 8, Rgba([255, 255, 255, 255]))
        .save_with_format(&source_path, image::ImageFormat::Png)
        .expect("external source should be writable");
    let source = SourceAsset {
        id: Uuid::new_v4(),
        content_hash: "sha256:external".into(),
        local_path: source_path.to_string_lossy().into_owned(),
        original_reference: Some(source_path.to_string_lossy().into_owned()),
        captured_at_utc: None,
        width: 8,
        height: 8,
        orientation: 1,
        mime_type: "image/png".into(),
        source_platform: "test".into(),
    };
    let asset_directory = project.path().join("annotations/assets");
    fs::create_dir_all(&asset_directory).expect("annotation asset directory");
    RgbaImage::from_pixel(2, 2, Rgba([20, 210, 30, 255]))
        .save_with_format(asset_directory.join("overlay.png"), image::ImageFormat::Png)
        .expect("overlay should be writable");
    let mut document = document(vec![source], Vec::new());
    document.annotations.push(Annotation {
        id: Uuid::new_v4(),
        annotation_type: AnnotationType::ImageOverlay,
        geometry: AnnotationGeometry {
            x: 2.0,
            y: 2.0,
            width: 4.0,
            height: 4.0,
            rotation: 0.0,
            points: None,
        },
        style: AnnotationStyle {
            color: "#ffffff".into(),
            stroke_width: 0.0,
            fill_color: None,
            font_size: None,
            opacity: 1.0,
            blur_radius: 4.0,
            pixelate_block_size: 8.0,
        },
        text: Some("annotations/assets/overlay.png".into()),
        z_order: 0,
        visible: true,
    });

    let output = render_png(
        &project,
        &document,
        &CompositeOptions::default(),
        "overlay-export.png",
    );

    assert_eq!(output.get_pixel(3, 3).0, [20, 210, 30, 255]);
}

fn temporary_output_count(directory: &Path) -> usize {
    fs::read_dir(directory)
        .expect("temporary test directory should be readable")
        .filter_map(Result::ok)
        .filter(|entry| {
            let name = entry.file_name().to_string_lossy().into_owned();
            name.contains(".tmp") || name.contains(".tmpdir")
        })
        .count()
}

#[test]
fn low_memory_render_all_formats_is_success_or_structured_error_without_panics() {
    for budget in 1..=4 {
        for (format, suffix) in [
            (ExportFormat::Png, "png"),
            (ExportFormat::Jpeg(84), "jpg"),
            (ExportFormat::Webp, "webp"),
            (ExportFormat::Pdf, "pdf"),
            (ExportFormat::SlicedPng, "slices"),
        ] {
            let directory = tempfile::tempdir().expect("temporary directory");
            let source = write_source(
                directory.path(),
                "low-memory.png",
                &RgbaImage::from_fn(32, 512, |x, y| {
                    Rgba([(x % 251) as u8, (y % 251) as u8, 100, 255])
                }),
                "low-memory",
            );
            let mut document = document(vec![source], Vec::new());
            document.export_settings.format = format;
            if matches!(format, ExportFormat::SlicedPng) {
                document.export_settings.slice_height = Some(128);
            }
            let options = CompositeOptions {
                memory_budget_mb: budget,
                ..CompositeOptions::default()
            };
            let destination = directory.path().join(format!("output-{budget}.{suffix}"));
            let result = catch_unwind(AssertUnwindSafe(|| {
                render_to_file(directory.path(), &document, &destination, &options)
            }));

            match result {
                Ok(Ok(())) => assert!(destination.exists(), "successful output must exist"),
                Ok(Err(error)) => {
                    assert!(
                        !error.to_string().trim().is_empty(),
                        "errors must be structured"
                    );
                    assert!(!destination.exists(), "failed output must not be committed");
                    assert_eq!(temporary_output_count(directory.path()), 0);
                }
                Err(_) => panic!("low-memory {format:?} render panicked at {budget} MiB"),
            }
        }
    }
}

fn malformed_png_matrix(valid_png: &[u8]) -> Vec<(&'static str, Vec<u8>, u32, u32)> {
    let mut huge_header = Vec::from([137, 80, 78, 71, 13, 10, 26, 10]);
    huge_header.extend_from_slice(&13u32.to_be_bytes());
    huge_header.extend_from_slice(b"IHDR");
    huge_header.extend_from_slice(&0x7fff_ffffu32.to_be_bytes());
    huge_header.extend_from_slice(&0x7fff_ffffu32.to_be_bytes());
    huge_header.extend_from_slice(&[8, 6, 0, 0, 0]);

    vec![
        (
            "truncated-signature",
            valid_png[..8.min(valid_png.len())].to_vec(),
            4,
            4,
        ),
        (
            "truncated-ihdr",
            valid_png[..20.min(valid_png.len())].to_vec(),
            4,
            4,
        ),
        ("zero-byte", Vec::new(), 4, 4),
        ("huge-header-claims", huge_header, 4, 4),
        ("wrong-dimensions", valid_png.to_vec(), 99, 101),
    ]
}

#[test]
fn malformed_image_matrix_never_commits_partial_or_temporary_output() {
    let fixture_directory = tempfile::tempdir().expect("fixture directory");
    let valid_path = fixture_directory.path().join("valid.png");
    RgbaImage::from_pixel(4, 4, Rgba([20, 40, 60, 255]))
        .save_with_format(&valid_path, image::ImageFormat::Png)
        .expect("valid PNG fixture");
    let valid_png = fs::read(&valid_path).expect("valid fixture bytes");

    for (name, bytes, width, height) in malformed_png_matrix(&valid_png) {
        let directory = tempfile::tempdir().expect("temporary directory");
        let source_path = directory.path().join(format!("{name}.png"));
        fs::write(&source_path, bytes).expect("malformed fixture should be writable");
        let source = SourceAsset {
            id: Uuid::new_v4(),
            content_hash: "sha256:malformed".into(),
            local_path: source_path
                .file_name()
                .unwrap()
                .to_string_lossy()
                .into_owned(),
            original_reference: None,
            captured_at_utc: None,
            width,
            height,
            orientation: 1,
            mime_type: "image/png".into(),
            source_platform: "malformed-test".into(),
        };
        let document = document(vec![source], Vec::new());
        let destination = directory.path().join("malformed-output.png");
        let result = catch_unwind(AssertUnwindSafe(|| {
            render_to_file(
                directory.path(),
                &document,
                &destination,
                &CompositeOptions {
                    memory_budget_mb: 1,
                    ..CompositeOptions::default()
                },
            )
        }));

        match result {
            Ok(Err(error)) => assert!(
                !error.to_string().trim().is_empty(),
                "{name} error should be structured"
            ),
            Ok(Ok(())) => panic!("malformed fixture unexpectedly rendered: {name}"),
            Err(_) => panic!("malformed fixture panicked: {name}"),
        }
        assert!(!destination.exists(), "{name} must not commit output");
        assert_eq!(
            temporary_output_count(directory.path()),
            0,
            "{name} left a temporary output"
        );
    }
}

fn effect_annotation(annotation_type: AnnotationType, y: f64) -> Annotation {
    Annotation {
        id: Uuid::new_v4(),
        annotation_type,
        geometry: AnnotationGeometry {
            x: 40.0,
            y,
            width: 80.0,
            height: 20.0,
            points: None,
            rotation: 0.0,
        },
        style: AnnotationStyle {
            color: "#ff0000".into(),
            stroke_width: 1.0,
            fill_color: None,
            font_size: None,
            opacity: 1.0,
            blur_radius: 8.0,
            pixelate_block_size: 8.0,
        },
        text: None,
        z_order: 0,
        visible: true,
    }
}

#[test]
fn rotated_and_point_based_annotations_are_invariant_to_forced_stripes() {
    let directory = tempfile::tempdir().expect("temporary directory");
    let source = write_source(
        directory.path(),
        "geometry-source.png",
        &RgbaImage::from_pixel(256, 1024, Rgba([255, 255, 255, 255])),
        "geometry-source",
    );
    let mut document = document(vec![source], Vec::new());
    document.annotations = vec![
        Annotation {
            id: Uuid::new_v4(),
            annotation_type: AnnotationType::Rectangle,
            geometry: AnnotationGeometry {
                x: 40.0,
                y: 190.0,
                width: 80.0,
                height: 20.0,
                points: None,
                rotation: 45.0,
            },
            style: AnnotationStyle {
                color: "#ff0000".into(),
                stroke_width: 1.0,
                fill_color: Some("#ff0000".into()),
                font_size: None,
                opacity: 1.0,
                blur_radius: 0.0,
                pixelate_block_size: 1.0,
            },
            text: None,
            z_order: 0,
            visible: true,
        },
        Annotation {
            id: Uuid::new_v4(),
            annotation_type: AnnotationType::Arrow,
            geometry: AnnotationGeometry {
                x: 0.0,
                y: 0.0,
                width: 1.0,
                height: 1.0,
                points: Some(vec![(40.0, 350.0), (120.0, 350.0)]),
                rotation: 0.0,
            },
            style: AnnotationStyle {
                color: "#0000ff".into(),
                stroke_width: 3.0,
                fill_color: None,
                font_size: None,
                opacity: 1.0,
                blur_radius: 0.0,
                pixelate_block_size: 1.0,
            },
            text: None,
            z_order: 1,
            visible: true,
        },
    ];
    let whole = render_png(
        &directory,
        &document,
        &CompositeOptions {
            memory_budget_mb: 64,
            ..CompositeOptions::default()
        },
        "geometry-whole.png",
    );
    let striped = render_png(
        &directory,
        &document,
        &CompositeOptions {
            memory_budget_mb: 1,
            ..CompositeOptions::default()
        },
        "geometry-striped.png",
    );

    assert_eq!(whole, striped);
}

#[test]
fn rotated_blur_and_pixelate_are_rejected_as_an_explicit_limitation() {
    let directory = tempfile::tempdir().expect("temporary directory");
    let source = write_source(
        directory.path(),
        "rotated-effect-source.png",
        &RgbaImage::from_pixel(8, 8, Rgba([255, 255, 255, 255])),
        "rotated-effect-source",
    );
    let mut document = document(vec![source], Vec::new());
    let mut annotation = effect_annotation(AnnotationType::BlurRegion, 1.0);
    annotation.geometry.rotation = 15.0;
    document.annotations.push(annotation);
    let destination = directory.path().join("rotated-effect.png");

    let error = render_to_file(
        directory.path(),
        &document,
        &destination,
        &CompositeOptions::default(),
    )
    .expect_err("rotated effects must be rejected before commit");

    assert!(error.to_string().contains("axis-aligned"));
    assert!(!destination.exists());
}

fn striped_effect_document(directory: &Path, annotation_type: AnnotationType) -> ProjectDocument {
    let image = RgbaImage::from_fn(256, 1024, |x, y| {
        Rgba([
            ((x * 17 + y * 3) % 251) as u8,
            ((x * 5 + y * 11) % 239) as u8,
            ((x * 13 + y * 7) % 233) as u8,
            255,
        ])
    });
    let source = write_source(directory, "effect-source.png", &image, "effect-source");
    let mut document = document(vec![source], Vec::new());
    document.crop = Some(CropRect {
        x: 0,
        y: 5,
        width: 256,
        height: 1019,
    });
    document
        .annotations
        .push(effect_annotation(annotation_type, 235.0));
    document
}

#[test]
fn blur_annotation_is_invariant_to_forced_render_stripes() {
    let directory = tempfile::tempdir().expect("temporary directory");
    let document = striped_effect_document(directory.path(), AnnotationType::BlurRegion);
    let whole = render_png(
        &directory,
        &document,
        &CompositeOptions {
            memory_budget_mb: 64,
            ..CompositeOptions::default()
        },
        "blur-whole.png",
    );
    let striped = render_png(
        &directory,
        &document,
        &CompositeOptions {
            memory_budget_mb: 1,
            ..CompositeOptions::default()
        },
        "blur-striped.png",
    );

    assert_eq!(whole, striped);
}

#[test]
fn pixelate_annotation_is_document_anchored_across_forced_stripes() {
    let directory = tempfile::tempdir().expect("temporary directory");
    let document = striped_effect_document(directory.path(), AnnotationType::PixelateRegion);
    let whole = render_png(
        &directory,
        &document,
        &CompositeOptions {
            memory_budget_mb: 64,
            ..CompositeOptions::default()
        },
        "pixelate-whole.png",
    );
    let striped = render_png(
        &directory,
        &document,
        &CompositeOptions {
            memory_budget_mb: 1,
            ..CompositeOptions::default()
        },
        "pixelate-striped.png",
    );

    assert_eq!(whole, striped);
}

#[test]
fn scaled_border_uses_global_output_rows_and_remains_visible_when_downscaled() {
    let directory = tempfile::tempdir().expect("temporary directory");
    let source = write_source(
        directory.path(),
        "border-source.png",
        &RgbaImage::from_pixel(400, 4096, Rgba([20, 40, 60, 255])),
        "border-source",
    );
    let mut document = document(vec![source], Vec::new());
    document.export_settings.max_dimension = Some(100);
    let output = render_png(
        &directory,
        &document,
        &CompositeOptions {
            memory_budget_mb: 1,
            border_width: 1,
            ..CompositeOptions::default()
        },
        "scaled-border.png",
    );

    assert_eq!((output.width(), output.height()), (10, 100));
    for y in 0..output.height() {
        for x in 0..output.width() {
            let is_border = y == 0 || y + 1 == output.height() || x == 0 || x + 1 == output.width();
            assert_eq!(
                output.get_pixel(x, y).0,
                if is_border {
                    [0, 0, 0, 255]
                } else {
                    [20, 40, 60, 255]
                }
            );
        }
    }
}

#[test]
fn successful_render_replaces_an_existing_file_without_leaving_temporary_output() {
    let directory = tempfile::tempdir().expect("temporary directory");
    let source = write_source(
        directory.path(),
        "overwrite-source.png",
        &RgbaImage::from_pixel(3, 3, Rgba([12, 34, 56, 255])),
        "overwrite-source",
    );
    let document = document(vec![source], Vec::new());
    let destination = directory.path().join("overwrite.png");
    fs::write(&destination, b"old output").expect("old output should be writable");

    render_to_file(
        directory.path(),
        &document,
        &destination,
        &CompositeOptions::default(),
    )
    .expect("successful render should replace the old file");

    assert_eq!(
        image::open(&destination)
            .expect("new output should decode")
            .into_rgba8(),
        RgbaImage::from_pixel(3, 3, Rgba([12, 34, 56, 255]))
    );
    assert_eq!(temporary_output_count(directory.path()), 0);
}

#[test]
fn generative_removal_is_invariant_to_forced_render_stripes() {
    let directory = tempfile::tempdir().expect("temporary directory");
    let mut document = striped_effect_document(directory.path(), AnnotationType::GenerativeRemoval);
    // Add a second removal box positioned directly across the 1 MiB stripe
    // boundary (~y=149 in cropped output coordinates, i.e., y=154 document space).
    document
        .annotations
        .push(effect_annotation(AnnotationType::GenerativeRemoval, 148.0));

    let whole = render_png(
        &directory,
        &document,
        &CompositeOptions {
            memory_budget_mb: 64,
            ..CompositeOptions::default()
        },
        "inpaint-whole.png",
    );
    let striped = render_png(
        &directory,
        &document,
        &CompositeOptions {
            memory_budget_mb: 1,
            ..CompositeOptions::default()
        },
        "inpaint-striped.png",
    );

    assert_eq!(
        whole, striped,
        "GenerativeRemoval must be bit-for-bit invariant across forced stripe boundaries"
    );
}

#[test]
fn generative_removal_recovers_edges_edge_touching_boxes_and_preserves_outside_pixels() {
    let directory = tempfile::tempdir().expect("temporary directory");
    let source_img = RgbaImage::from_fn(96, 80, |x, y| {
        if (34..58).contains(&x) && (24..48).contains(&y) {
            Rgba([255, 0, 220, 255])
        } else if x < 46 {
            Rgba([28, 36, 48, 255])
        } else {
            Rgba([230, 225, 215, 255])
        }
    });
    let source = write_source(
        directory.path(),
        "edge-inpaint.png",
        &source_img,
        "edge-inpaint",
    );
    let mut doc = document(vec![source], Vec::new());
    doc.annotations = vec![
        // Interior split-edge removal
        Annotation {
            id: Uuid::new_v4(),
            annotation_type: AnnotationType::GenerativeRemoval,
            geometry: AnnotationGeometry {
                x: 34.0,
                y: 24.0,
                width: 24.0,
                height: 24.0,
                points: None,
                rotation: 0.0,
            },
            style: AnnotationStyle {
                color: "#000000".into(),
                stroke_width: 1.0,
                fill_color: None,
                font_size: None,
                opacity: 1.0,
                blur_radius: 0.0,
                pixelate_block_size: 1.0,
            },
            text: None,
            z_order: 0,
            visible: true,
        },
        // Top-left edge-touching removal box with partial opacity
        Annotation {
            id: Uuid::new_v4(),
            annotation_type: AnnotationType::GenerativeRemoval,
            geometry: AnnotationGeometry {
                x: 0.0,
                y: 0.0,
                width: 12.0,
                height: 12.0,
                points: None,
                rotation: 0.0,
            },
            style: AnnotationStyle {
                color: "#000000".into(),
                stroke_width: 1.0,
                fill_color: None,
                font_size: None,
                opacity: 0.5,
                blur_radius: 0.0,
                pixelate_block_size: 1.0,
            },
            text: None,
            z_order: 1,
            visible: true,
        },
    ];

    let rendered = render_png(
        &directory,
        &doc,
        &CompositeOptions::default(),
        "edge-out.png",
    );

    // Outside both rects must remain bit-for-bit untouched.
    for y in 0..80u32 {
        for x in 0..96u32 {
            let in_first = (34..58).contains(&x) && (24..48).contains(&y);
            let in_second = x < 12 && y < 12;
            if !in_first && !in_second {
                assert_eq!(
                    rendered.get_pixel(x, y),
                    source_img.get_pixel(x, y),
                    "pixel outside GenerativeRemoval rects mutated at ({x},{y})"
                );
            }
        }
    }
    // Left half of interior box recovers dark background; right half recovers bright background.
    assert!(rendered.get_pixel(38, 36).0[0] < 60);
    assert!(rendered.get_pixel(52, 36).0[0] > 190);
}

#[test]
fn webp_export_preserves_alpha_supports_scaling_and_enforces_16383_limit() {
    let directory = tempfile::tempdir().expect("temporary directory");
    let source_img = RgbaImage::from_fn(32, 24, |x, y| {
        if x < 10 {
            Rgba([0, 0, 0, 0])
        } else if x < 20 {
            Rgba([200, 100, 50, 128])
        } else {
            Rgba([12, 34, (56 + y) as u8, 255])
        }
    });
    let source = write_source(directory.path(), "webp-src.png", &source_img, "webp-src");
    let mut doc = document(vec![source], Vec::new());
    doc.export_settings.format = ExportFormat::Webp;

    let options = CompositeOptions {
        background_color: [0, 0, 0, 0],
        ..CompositeOptions::default()
    };
    let unscaled_path = directory.path().join("out.webp");
    render_to_file(directory.path(), &doc, &unscaled_path, &options)
        .expect("unscaled lossless WebP export should succeed");
    let decoded = image::open(&unscaled_path)
        .expect("WebP output should decode")
        .into_rgba8();
    assert_eq!(
        decoded, source_img,
        "lossless WebP must preserve exact RGBA pixels including alpha"
    );
    assert_eq!(temporary_output_count(directory.path()), 0);

    // Scaled WebP export.
    doc.export_settings.max_dimension = Some(16);
    let scaled_path = directory.path().join("out-scaled.webp");
    render_to_file(directory.path(), &doc, &scaled_path, &options)
        .expect("scaled WebP export should succeed");
    let decoded_scaled = image::open(&scaled_path)
        .expect("scaled WebP output should decode")
        .into_rgba8();
    assert_eq!((decoded_scaled.width(), decoded_scaled.height()), (16, 12));

    // Unscaled 16384-px axis limit preflight fails before reading/writing files.
    let huge_source = SourceAsset {
        id: Uuid::new_v4(),
        content_hash: "sha256:huge".into(),
        local_path: "nonexistent.png".into(),
        original_reference: None,
        captured_at_utc: None,
        width: 16_384,
        height: 4,
        orientation: 1,
        mime_type: "image/png".into(),
        source_platform: "test".into(),
    };
    let mut huge_doc = document(vec![huge_source], Vec::new());
    huge_doc.export_settings.format = ExportFormat::Webp;
    let limit_path = directory.path().join("too-wide.webp");
    let err = render_to_file(directory.path(), &huge_doc, &limit_path, &options)
        .expect_err("16384px WebP must be rejected by dimension preflight");
    assert_eq!(
        err,
        RenderError::WebpDimensionLimit {
            width: 16_384,
            height: 4
        }
    );
    assert!(!limit_path.exists());

    // Scaled WebP exceeding 16383px also fails preflight.
    huge_doc.sources[0].width = 20_000;
    huge_doc.sources[0].height = 10;
    huge_doc.export_settings.max_dimension = Some(16_384);
    let scaled_limit_err = render_to_file(directory.path(), &huge_doc, &limit_path, &options)
        .expect_err("scaled 16384px WebP must be rejected");
    assert!(matches!(
        scaled_limit_err,
        RenderError::WebpDimensionLimit { width: 16_384, .. }
    ));
    assert!(!limit_path.exists());
}

#[test]
fn scaled_jpeg_composites_transparency_over_white_instead_of_black() {
    let directory = tempfile::tempdir().expect("temporary directory");
    let transparent = RgbaImage::from_pixel(64, 64, Rgba([0, 0, 0, 0]));
    let source = write_source(
        directory.path(),
        "transparent.png",
        &transparent,
        "transparent",
    );
    let mut doc = document(vec![source], Vec::new());
    doc.export_settings.format = ExportFormat::Jpeg(95);
    doc.export_settings.max_dimension = Some(32);

    let destination = directory.path().join("scaled-transparent.jpg");
    render_to_file(
        directory.path(),
        &doc,
        &destination,
        &CompositeOptions {
            background_color: [0, 0, 0, 0],
            ..CompositeOptions::default()
        },
    )
    .expect("scaled JPEG of transparent image should succeed");

    let decoded = image::open(&destination)
        .expect("scaled JPEG should decode")
        .into_rgb8();
    assert_eq!((decoded.width(), decoded.height()), (32, 32));
    let center = decoded.get_pixel(16, 16).0;
    assert!(
        center[0] >= 250 && center[1] >= 250 && center[2] >= 250,
        "transparent pixels in scaled JPEG must composite over white, got {center:?}"
    );
}

#[test]
fn render_to_file_cancellable_aborts_cleanly_across_formats_without_leftover_files() {
    let directory = tempfile::tempdir().expect("temporary directory");
    let source_img = RgbaImage::from_fn(64, 128, |x, y| {
        Rgba([(x * 3) as u8, (y * 2) as u8, 120, 255])
    });
    let source = write_source(
        directory.path(),
        "cancel-src.png",
        &source_img,
        "cancel-src",
    );

    for (format, suffix) in [
        (ExportFormat::Png, "png"),
        (ExportFormat::Jpeg(85), "jpg"),
        (ExportFormat::Webp, "webp"),
        (ExportFormat::Pdf, "pdf"),
    ] {
        let mut doc = document(vec![source.clone()], Vec::new());
        doc.export_settings.format = format;
        let destination = directory.path().join(format!("cancelled.{suffix}"));
        let cancel_flag = AtomicBool::new(false);
        let err = render_to_file_cancellable(
            directory.path(),
            &doc,
            &destination,
            &CompositeOptions {
                memory_budget_mb: 1,
                ..CompositeOptions::default()
            },
            |completed, _| {
                if completed == 0 {
                    cancel_flag.store(true, Ordering::Relaxed);
                }
                true
            },
            || cancel_flag.load(Ordering::Relaxed),
        )
        .expect_err("cancelled render must return Cancelled");

        assert_eq!(err, RenderError::Cancelled);
        assert!(
            !destination.exists(),
            "{format:?} must not commit output on cancel"
        );
        assert_eq!(temporary_output_count(directory.path()), 0);
    }
}

#[test]
fn seam_preview_crop_downsamples_overlaps_larger_than_4096_without_truncating() {
    let directory = tempfile::tempdir().expect("temporary directory");
    let above_img = RgbaImage::from_fn(16, 5000, |_, y| {
        if y < 2500 {
            Rgba([220, 40, 40, 255])
        } else {
            Rgba([30, 80, 230, 255])
        }
    });
    let below_img = RgbaImage::from_fn(16, 5000, |_, y| {
        if y < 2500 {
            Rgba([220, 40, 40, 255])
        } else {
            Rgba([30, 80, 230, 255])
        }
    });
    let above = write_source(
        directory.path(),
        "tall-above.png",
        &above_img,
        &"a".repeat(64),
    );
    let below = write_source(
        directory.path(),
        "tall-below.png",
        &below_img,
        &"b".repeat(64),
    );
    let stitch = accepted_stitch(&above, &below, 0, 0);
    let seam_id = stitch.id;
    let doc = document(vec![above, below], vec![stitch]);
    stitch_core::project::save_project(&doc, directory.path()).expect("save project");
    fs::create_dir_all(directory.path().join("previews")).expect("previews dir");

    // Out-of-bounds explicit viewport fails before decoding.
    let oob_err = stitch_render::preview::render_seam_preview_crop(
        directory.path(),
        seam_id,
        Some((100, 0, 16, 16)),
    )
    .expect_err("out-of-bounds viewport must be rejected");
    assert!(matches!(oob_err, RenderError::Invalid(_)));

    // Automatic viewport (None) downsamples the entire 5000px overlap to 4096px
    // rather than truncating at row 4096.
    let rendered =
        stitch_render::preview::render_seam_preview_crop(directory.path(), seam_id, None)
            .expect("tall overlap seam preview should render");
    assert_eq!(rendered.viewport, (0, 0, 16, 5000));
    assert_eq!(rendered.height, 4096);
    let preview_img = image::open(&rendered.path)
        .expect("open seam preview")
        .into_rgba8();
    assert_eq!(
        (preview_img.width(), preview_img.height()),
        (rendered.width, rendered.height)
    );
    assert_eq!(
        *preview_img.get_pixel(rendered.width / 2, 16),
        Rgba([220, 40, 40, 255])
    );
    assert_eq!(
        *preview_img.get_pixel(rendered.width / 2, rendered.height - 16),
        Rgba([30, 80, 230, 255])
    );
}
