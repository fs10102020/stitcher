use std::path::{Path, PathBuf};

use image::{imageops::FilterType, ImageFormat, Rgba, RgbaImage};
use stitch_core::types::ProjectDocument;

use crate::annotations::validate_annotations_for_render;
use crate::error::RenderError;
use crate::preview::{preview_composite_options, render_preview_image_for_view, scaled_dimension};
use crate::tiled_canvas::{
    atomic_save_png, blend_pixel, build_layout, document_view, rgba_bytes, validate_render_request,
    ViewRect,
};

const PHONE_PORTRAIT_BYTES: &[u8] =
    include_bytes!("../../../packages/stitcher_desktop/assets/mockups/phone-portrait.png");
const TABLET_LANDSCAPE_BYTES: &[u8] =
    include_bytes!("../../../packages/stitcher_desktop/assets/mockups/tablet-landscape.png");
const BROWSER_WINDOW_BYTES: &[u8] =
    include_bytes!("../../../packages/stitcher_desktop/assets/mockups/browser-window.png");

/// Clean neutral dark backdrop used behind letterboxed (`Contain`) and
/// semi-transparent screen content.
const SCREEN_BACKDROP: Rgba<u8> = Rgba([18, 22, 30, 255]);

/// Max intermediate axis length before `Cover`/`CoverTop` pre-crops source
/// pixels before running Lanczos3 resampling.
const MAX_DIRECT_RESIZE_AXIS: u32 = 4096;

/// Max intermediate preview axis length when rendering a stitched project for
/// a device mockup before cropping to the visible `Cover`/`CoverTop` window.
const MAX_FULL_VIEW_PREVIEW_AXIS: u32 = 2048;

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum DeviceMockupPreset {
    PhonePortrait,
    TabletLandscape,
    BrowserWindow,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
pub enum MockupFitMode {
    Contain,
    Cover,
    #[default]
    CoverTop,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct DeviceMockupSpec {
    pub screen_left: u32,
    pub screen_top: u32,
    pub screen_width: u32,
    pub screen_height: u32,
    pub corner_radius: u32,
    pub fit: MockupFitMode,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct MockupRenderResult {
    pub output_path: PathBuf,
    pub width: u32,
    pub height: u32,
    pub mockup_id: String,
}

impl DeviceMockupPreset {
    pub fn from_id(id: &str) -> Option<Self> {
        match id {
            "phone-portrait" => Some(Self::PhonePortrait),
            "tablet-landscape" => Some(Self::TabletLandscape),
            "browser-window" => Some(Self::BrowserWindow),
            _ => None,
        }
    }

    pub fn id(&self) -> &'static str {
        match self {
            Self::PhonePortrait => "phone-portrait",
            Self::TabletLandscape => "tablet-landscape",
            Self::BrowserWindow => "browser-window",
        }
    }

    pub fn spec(&self) -> DeviceMockupSpec {
        match self {
            Self::PhonePortrait => DeviceMockupSpec {
                screen_left: 48,
                screen_top: 86,
                screen_width: 304,
                screen_height: 628,
                corner_radius: 28,
                fit: MockupFitMode::default(),
            },
            Self::TabletLandscape => DeviceMockupSpec {
                screen_left: 82,
                screen_top: 48,
                screen_width: 836,
                screen_height: 604,
                corner_radius: 24,
                fit: MockupFitMode::default(),
            },
            Self::BrowserWindow => DeviceMockupSpec {
                screen_left: 32,
                screen_top: 72,
                screen_width: 936,
                screen_height: 596,
                corner_radius: 4,
                fit: MockupFitMode::default(),
            },
        }
    }

    fn frame_bytes(&self) -> &'static [u8] {
        match self {
            Self::PhonePortrait => PHONE_PORTRAIT_BYTES,
            Self::TabletLandscape => TABLET_LANDSCAPE_BYTES,
            Self::BrowserWindow => BROWSER_WINDOW_BYTES,
        }
    }
}

/// Composites an in-memory RGBA image inside the screen area of `preset`.
///
/// The checked-in mockup PNGs carry opaque placeholder screen art inside an
/// opaque bezel with transparent outer corners, so the frame is loaded first
/// and the rounded-corner-clipped content is linear-light blended into the
/// screen rectangle on top of it.
pub fn render_image_in_mockup(
    content: &RgbaImage,
    preset: DeviceMockupPreset,
    fit: MockupFitMode,
) -> Result<RgbaImage, RenderError> {
    if content.width() == 0 || content.height() == 0 {
        return Err(RenderError::invalid(
            "mockup content image must have non-zero dimensions",
        ));
    }

    let mut frame = decode_preset_frame(preset)?;
    let spec = preset.spec();
    validate_frame_bounds(&frame, &spec)?;

    let screen = render_screen_content(content, &spec, fit)?;
    composite_screen_into_frame(&mut frame, &screen, &spec);
    Ok(frame)
}

/// Renders a stitched project into a device mockup PNG without allocating a
/// full-resolution whole-canvas buffer.
pub fn render_project_mockup(
    doc: &ProjectDocument,
    project_dir: &Path,
    preset: DeviceMockupPreset,
    fit: MockupFitMode,
    include_annotations: bool,
    output_path: &Path,
    memory_budget_bytes: usize,
) -> Result<MockupRenderResult, RenderError> {
    validate_output_path(output_path)?;
    if memory_budget_bytes == 0 {
        return Err(RenderError::invalid(
            "mockup memory budget must be greater than zero",
        ));
    }

    let options = preview_composite_options(doc);
    validate_render_request(doc, &options)?;
    if include_annotations && options.enable_annotations {
        validate_annotations_for_render(&doc.annotations)?;
    }

    let layout = build_layout(doc, &options)?;
    let full_view = document_view(doc, &layout, &options)?;
    let spec = preset.spec();

    let mut frame = decode_preset_frame(preset)?;
    validate_frame_bounds(&frame, &spec)?;
    let mockup_bytes = rgba_bytes(frame.width(), frame.height())?
        .checked_add(rgba_bytes(spec.screen_width, spec.screen_height)?)
        .ok_or_else(|| {
            RenderError::Overflow("mockup buffer size overflows this platform".into())
        })?;
    if mockup_bytes > memory_budget_bytes {
        return Err(RenderError::MemoryBudgetExceeded(format!(
            "mockup frame requires {mockup_bytes} bytes, exceeding the {memory_budget_bytes}-byte budget"
        )));
    }

    let (render_view, scale) = select_project_preview_view_and_scale(
        full_view,
        &spec,
        fit,
        include_annotations && options.enable_annotations && !doc.annotations.is_empty(),
        memory_budget_bytes,
    )?;

    let rendered_content = render_preview_image_for_view(
        doc,
        project_dir,
        &layout,
        render_view,
        full_view,
        scale,
        &options,
        include_annotations,
        memory_budget_bytes,
    )?;

    let screen = render_screen_content(&rendered_content, &spec, fit)?;
    drop(rendered_content);
    composite_screen_into_frame(&mut frame, &screen, &spec);
    drop(screen);

    atomic_save_png(&frame, output_path)?;
    Ok(MockupRenderResult {
        output_path: output_path.to_path_buf(),
        width: frame.width(),
        height: frame.height(),
        mockup_id: preset.id().to_owned(),
    })
}

/// Decodes a standalone image via `stitch_formats`'s bounded decoder, frames
/// it inside `preset`, and atomically writes the resulting PNG.
pub fn render_image_file_mockup(
    input_path: &Path,
    preset: DeviceMockupPreset,
    fit: MockupFitMode,
    output_path: &Path,
) -> Result<MockupRenderResult, RenderError> {
    validate_output_path(output_path)?;
    let decoded = stitch_formats::decode_image(input_path).map_err(|error| {
        RenderError::SourceDecodeFailed {
            path: input_path.display().to_string(),
            detail: error.to_string(),
        }
    })?;
    let rgba = decoded.into_rgba8();
    let composited = render_image_in_mockup(&rgba, preset, fit)?;
    atomic_save_png(&composited, output_path)?;
    Ok(MockupRenderResult {
        output_path: output_path.to_path_buf(),
        width: composited.width(),
        height: composited.height(),
        mockup_id: preset.id().to_owned(),
    })
}

fn validate_output_path(output_path: &Path) -> Result<(), RenderError> {
    if output_path.as_os_str().is_empty() || output_path.file_name().is_none() {
        return Err(RenderError::invalid(
            "mockup output path must include a file name",
        ));
    }
    if output_path.is_dir() {
        return Err(RenderError::io(
            output_path,
            "mockup output path points to an existing directory",
        ));
    }
    Ok(())
}

fn decode_preset_frame(preset: DeviceMockupPreset) -> Result<RgbaImage, RenderError> {
    let decoded = image::load_from_memory_with_format(preset.frame_bytes(), ImageFormat::Png)
        .map_err(|error| {
            RenderError::invalid(format!(
                "failed to decode embedded mockup frame {}: {error}",
                preset.id()
            ))
        })?;
    Ok(decoded.into_rgba8())
}

fn validate_frame_bounds(frame: &RgbaImage, spec: &DeviceMockupSpec) -> Result<(), RenderError> {
    if spec.screen_width == 0 || spec.screen_height == 0 {
        return Err(RenderError::invalid(
            "mockup screen rectangle must have non-zero dimensions",
        ));
    }
    let right = spec
        .screen_left
        .checked_add(spec.screen_width)
        .ok_or_else(|| RenderError::Overflow("mockup screen right edge overflows".into()))?;
    let bottom = spec
        .screen_top
        .checked_add(spec.screen_height)
        .ok_or_else(|| RenderError::Overflow("mockup screen bottom edge overflows".into()))?;
    if right > frame.width() || bottom > frame.height() {
        return Err(RenderError::invalid(format!(
            "mockup screen bounds ({}, {} {}x{}) exceed {}x{} frame",
            spec.screen_left,
            spec.screen_top,
            spec.screen_width,
            spec.screen_height,
            frame.width(),
            frame.height()
        )));
    }
    Ok(())
}

fn select_project_preview_view_and_scale(
    full_view: ViewRect,
    spec: &DeviceMockupSpec,
    fit: MockupFitMode,
    has_annotations: bool,
    memory_budget_bytes: usize,
) -> Result<(ViewRect, f64), RenderError> {
    let sw = f64::from(spec.screen_width);
    let sh = f64::from(spec.screen_height);
    let vw = f64::from(full_view.width);
    let vh = f64::from(full_view.height);

    let base_scale = match fit {
        MockupFitMode::Contain => (sw / vw).min(sh / vh),
        MockupFitMode::Cover | MockupFitMode::CoverTop => (sw / vw).max(sh / vh),
    };

    // Prefer rendering the full view when it fits comfortably at 2x oversample;
    // otherwise restrict `Cover`/`CoverTop` to the visible document slice so
    // tall stitched canvases never allocate a whole-canvas buffer.
    let two_x_scale = (base_scale * 2.0).min(1.0);
    let full_w_2x = scaled_dimension(full_view.width, two_x_scale);
    let full_h_2x = scaled_dimension(full_view.height, two_x_scale);
    let full_bytes_2x = rgba_bytes(full_w_2x, full_h_2x)?;
    let peak_multiplier = if has_annotations { 4 } else { 2 };

    let render_view = match fit {
        MockupFitMode::Contain => full_view,
        MockupFitMode::Cover | MockupFitMode::CoverTop
            if full_w_2x <= MAX_FULL_VIEW_PREVIEW_AXIS
                && full_h_2x <= MAX_FULL_VIEW_PREVIEW_AXIS
                && full_bytes_2x.saturating_mul(peak_multiplier) <= memory_budget_bytes =>
        {
            full_view
        }
        MockupFitMode::Cover | MockupFitMode::CoverTop => {
            let visible_w = ((sw / base_scale).ceil() as u32).clamp(1, full_view.width);
            let visible_h = ((sh / base_scale).ceil() as u32).clamp(1, full_view.height);
            let sub_x = full_view
                .x
                .saturating_add(i64::from((full_view.width - visible_w) / 2));
            let sub_y = match fit {
                MockupFitMode::CoverTop => full_view.y,
                MockupFitMode::Cover => full_view
                    .y
                    .saturating_add(i64::from((full_view.height - visible_h) / 2)),
                MockupFitMode::Contain => full_view.y,
            };
            ViewRect {
                x: sub_x,
                y: sub_y,
                width: visible_w,
                height: visible_h,
            }
        }
    };

    // Use 2x oversampling when the budget allows it, degrading gracefully to 1x
    // under tight memory budgets before letting the budget guard fail closed.
    let one_x_scale = base_scale.min(1.0);
    let bytes_at_2x = rgba_bytes(
        scaled_dimension(render_view.width, two_x_scale),
        scaled_dimension(render_view.height, two_x_scale),
    )?;
    let scale = if bytes_at_2x.saturating_mul(peak_multiplier) <= memory_budget_bytes {
        two_x_scale
    } else {
        one_x_scale
    };

    Ok((render_view, scale))
}

fn render_screen_content(
    content: &RgbaImage,
    spec: &DeviceMockupSpec,
    fit: MockupFitMode,
) -> Result<RgbaImage, RenderError> {
    let sw = spec.screen_width;
    let sh = spec.screen_height;
    let cw = content.width();
    let ch = content.height();

    let mut screen = RgbaImage::from_pixel(sw, sh, SCREEN_BACKDROP);

    match fit {
        MockupFitMode::Contain => {
            let (target_w, target_h) =
                if u64::from(sw) * u64::from(ch) <= u64::from(sh) * u64::from(cw) {
                    let target_h = ((f64::from(ch) * f64::from(sw) / f64::from(cw)).round() as u32)
                        .clamp(1, sh);
                    (sw, target_h)
                } else {
                    let target_w = ((f64::from(cw) * f64::from(sh) / f64::from(ch)).round() as u32)
                        .clamp(1, sw);
                    (target_w, sh)
                };
            let resized = if target_w == cw && target_h == ch {
                None
            } else {
                Some(image::imageops::resize(
                    content,
                    target_w,
                    target_h,
                    FilterType::Lanczos3,
                ))
            };
            let placed = resized.as_ref().unwrap_or(content);
            let offset_x = (sw - target_w) / 2;
            let offset_y = (sh - target_h) / 2;
            for y in 0..target_h {
                for x in 0..target_w {
                    blend_pixel(
                        screen.get_pixel_mut(offset_x + x, offset_y + y),
                        *placed.get_pixel(x, y),
                    );
                }
            }
        }
        MockupFitMode::Cover | MockupFitMode::CoverTop => {
            let (scale, scaled_w, scaled_h) =
                if u64::from(sw) * u64::from(ch) >= u64::from(sh) * u64::from(cw) {
                    let scale = f64::from(sw) / f64::from(cw);
                    let scaled_h = ((f64::from(ch) * scale).round() as u32).max(sh);
                    (scale, sw, scaled_h)
                } else {
                    let scale = f64::from(sh) / f64::from(ch);
                    let scaled_w = ((f64::from(cw) * scale).round() as u32).max(sw);
                    (scale, scaled_w, sh)
                };

            let crop_x = (scaled_w - sw) / 2;
            let crop_y = match fit {
                MockupFitMode::CoverTop => 0,
                MockupFitMode::Cover => (scaled_h - sh) / 2,
                MockupFitMode::Contain => 0,
            };

            if scaled_w == cw && scaled_h == ch {
                for y in 0..sh {
                    for x in 0..sw {
                        blend_pixel(
                            screen.get_pixel_mut(x, y),
                            *content.get_pixel(crop_x + x, crop_y + y),
                        );
                    }
                }
            } else if scaled_w <= MAX_DIRECT_RESIZE_AXIS && scaled_h <= MAX_DIRECT_RESIZE_AXIS {
                let resized =
                    image::imageops::resize(content, scaled_w, scaled_h, FilterType::Lanczos3);
                for y in 0..sh {
                    for x in 0..sw {
                        blend_pixel(
                            screen.get_pixel_mut(x, y),
                            *resized.get_pixel(crop_x + x, crop_y + y),
                        );
                    }
                }
            } else {
                // Pre-crop extreme aspect-ratio inputs with Lanczos support
                // padding so standalone ultra-tall CLI images stay bounded.
                let pad = (4.0 / scale.min(1.0)).ceil().max(4.0) as u32;
                let src_x0 = ((f64::from(crop_x) / scale).floor() as u32)
                    .saturating_sub(pad)
                    .min(cw.saturating_sub(1));
                let src_y0 = ((f64::from(crop_y) / scale).floor() as u32)
                    .saturating_sub(pad)
                    .min(ch.saturating_sub(1));
                let src_x1 = ((f64::from(crop_x + sw) / scale).ceil() as u32)
                    .saturating_add(pad)
                    .clamp(src_x0.saturating_add(1), cw);
                let src_y1 = ((f64::from(crop_y + sh) / scale).ceil() as u32)
                    .saturating_add(pad)
                    .clamp(src_y0.saturating_add(1), ch);
                let sub_w = src_x1 - src_x0;
                let sub_h = src_y1 - src_y0;
                let sub_image =
                    image::imageops::crop_imm(content, src_x0, src_y0, sub_w, sub_h).to_image();
                let sub_scaled_w = ((f64::from(sub_w) * scale).round() as u32).max(sw);
                let sub_scaled_h = ((f64::from(sub_h) * scale).round() as u32).max(sh);
                let resized = image::imageops::resize(
                    &sub_image,
                    sub_scaled_w,
                    sub_scaled_h,
                    FilterType::Lanczos3,
                );
                let local_crop_x = crop_x
                    .saturating_sub((f64::from(src_x0) * scale).round() as u32)
                    .min(sub_scaled_w - sw);
                let local_crop_y = crop_y
                    .saturating_sub((f64::from(src_y0) * scale).round() as u32)
                    .min(sub_scaled_h - sh);
                for y in 0..sh {
                    for x in 0..sw {
                        blend_pixel(
                            screen.get_pixel_mut(x, y),
                            *resized.get_pixel(local_crop_x + x, local_crop_y + y),
                        );
                    }
                }
            }
        }
    }

    Ok(screen)
}

fn composite_screen_into_frame(frame: &mut RgbaImage, screen: &RgbaImage, spec: &DeviceMockupSpec) {
    let sw = spec.screen_width;
    let sh = spec.screen_height;
    let radius = spec.corner_radius;
    for ly in 0..sh {
        for lx in 0..sw {
            let coverage = rounded_rect_coverage(lx, ly, sw, sh, radius);
            if coverage <= 0.0 {
                continue;
            }
            let mut pixel = *screen.get_pixel(lx, ly);
            pixel[3] = (f32::from(pixel[3]) * coverage).round().clamp(0.0, 255.0) as u8;
            blend_pixel(
                frame.get_pixel_mut(spec.screen_left + lx, spec.screen_top + ly),
                pixel,
            );
        }
    }
}

/// Anti-aliased coverage in `[0.0, 1.0]` for pixel `(x, y)` inside a
/// `width x height` rectangle with rounded `corner_radius`.
fn rounded_rect_coverage(x: u32, y: u32, width: u32, height: u32, corner_radius: u32) -> f32 {
    if corner_radius == 0 {
        return 1.0;
    }
    let half_w = width as f32 * 0.5;
    let half_h = height as f32 * 0.5;
    let radius = (corner_radius as f32).min(half_w).min(half_h);
    let dx = (x as f32 + 0.5 - half_w).abs() - (half_w - radius);
    let dy = (y as f32 + 0.5 - half_h).abs() - (half_h - radius);
    let outside = (dx.max(0.0).powi(2) + dy.max(0.0).powi(2)).sqrt();
    let inside = dx.max(dy).min(0.0);
    let signed_distance = outside + inside - radius;
    (0.5 - signed_distance).clamp(0.0, 1.0)
}

#[cfg(test)]
mod tests {
    use super::*;
    use stitch_core::project;
    use stitch_core::types::{
        Annotation, AnnotationGeometry, AnnotationStyle, AnnotationType, CompositionMode, CropRect,
        SourceAsset,
    };
    use uuid::Uuid;

    fn write_test_project(dir: &Path, sources_spec: Vec<(u32, u32, RgbaImage)>) -> ProjectDocument {
        let sources_dir = dir.join("sources");
        std::fs::create_dir_all(&sources_dir).expect("sources dir");
        let mut doc = ProjectDocument::empty();
        doc.composition_mode = CompositionMode::Vertical;
        for (index, (width, height, image)) in sources_spec.into_iter().enumerate() {
            let file_name = format!("src-{index}.png");
            image
                .save(sources_dir.join(&file_name))
                .expect("save source");
            doc.sources.push(SourceAsset {
                id: Uuid::from_u128((index + 1) as u128),
                content_hash: format!("sha256:{:064x}", index + 1),
                local_path: format!("sources/{file_name}"),
                original_reference: None,
                captured_at_utc: None,
                width,
                height,
                orientation: 1,
                mime_type: "image/png".into(),
                source_platform: "test".into(),
            });
        }
        doc.rebuild_source_placements();
        project::save_project(&doc, dir).expect("save project");
        doc
    }

    #[test]
    fn all_presets_composite_with_exact_frame_dimensions_and_visible_center() {
        let presets = [
            (DeviceMockupPreset::PhonePortrait, 400, 800),
            (DeviceMockupPreset::TabletLandscape, 1000, 700),
            (DeviceMockupPreset::BrowserWindow, 1000, 700),
        ];
        let bright_magenta = Rgba([240, 32, 180, 255]);

        for (preset, expected_w, expected_h) in presets {
            let base_frame = decode_preset_frame(preset).expect("decode frame");
            assert_eq!(
                (base_frame.width(), base_frame.height()),
                (expected_w, expected_h)
            );

            let spec = preset.spec();
            let content =
                RgbaImage::from_pixel(spec.screen_width, spec.screen_height, bright_magenta);
            let composited =
                render_image_in_mockup(&content, preset, MockupFitMode::CoverTop).expect("render");

            assert_eq!(
                (composited.width(), composited.height()),
                (expected_w, expected_h)
            );

            let center_x = spec.screen_left + spec.screen_width / 2;
            let center_y = spec.screen_top + spec.screen_height / 2;
            assert_eq!(
                *composited.get_pixel(center_x, center_y),
                bright_magenta,
                "center of {} screen must reflect input content",
                preset.id()
            );

            // Outer bezel & transparent corner pixels remain identical to frame PNG.
            assert_eq!(composited.get_pixel(0, 0), base_frame.get_pixel(0, 0));
            assert_eq!(
                composited.get_pixel(spec.screen_left - 8, center_y),
                base_frame.get_pixel(spec.screen_left - 8, center_y),
            );
            assert_eq!(
                composited.get_pixel(spec.screen_left + spec.screen_width + 8, center_y),
                base_frame.get_pixel(spec.screen_left + spec.screen_width + 8, center_y),
            );
        }
    }

    #[test]
    fn rounded_corner_pixels_outside_radius_remain_unmodified() {
        let bright_green = Rgba([0, 255, 40, 255]);
        for preset in [
            DeviceMockupPreset::PhonePortrait,
            DeviceMockupPreset::TabletLandscape,
            DeviceMockupPreset::BrowserWindow,
        ] {
            let base_frame = decode_preset_frame(preset).expect("decode frame");
            let spec = preset.spec();
            let content =
                RgbaImage::from_pixel(spec.screen_width, spec.screen_height, bright_green);
            let composited =
                render_image_in_mockup(&content, preset, MockupFitMode::CoverTop).expect("render");

            // Top-left corner pixel (0, 0) of the screen rect lies outside every
            // preset's corner radius (`28`, `24`, `4`), so it must remain intact.
            assert_eq!(
                composited.get_pixel(spec.screen_left, spec.screen_top),
                base_frame.get_pixel(spec.screen_left, spec.screen_top),
                "corner pixel of {} must be clipped outside radius",
                preset.id()
            );
            assert_eq!(
                composited.get_pixel(
                    spec.screen_left + spec.screen_width - 1,
                    spec.screen_top + spec.screen_height - 1
                ),
                base_frame.get_pixel(
                    spec.screen_left + spec.screen_width - 1,
                    spec.screen_top + spec.screen_height - 1
                ),
            );
        }
    }

    #[test]
    fn contain_cover_and_cover_top_place_tall_two_tone_image_distinctly() {
        let preset = DeviceMockupPreset::PhonePortrait;
        let spec = preset.spec();
        let top_red = Rgba([220, 40, 40, 255]);
        let bottom_blue = Rgba([30, 90, 230, 255]);

        // Tall 304x1600 two-tone image: top half red (y < 800), bottom half blue (y >= 800).
        let tall = RgbaImage::from_fn(
            304,
            1600,
            |_, y| {
                if y < 800 {
                    top_red
                } else {
                    bottom_blue
                }
            },
        );

        let contain = render_image_in_mockup(&tall, preset, MockupFitMode::Contain).unwrap();
        let cover = render_image_in_mockup(&tall, preset, MockupFitMode::Cover).unwrap();
        let cover_top = render_image_in_mockup(&tall, preset, MockupFitMode::CoverTop).unwrap();

        let cx = spec.screen_left + spec.screen_width / 2;
        let top_probe_y = spec.screen_top + 40;
        let bottom_probe_y = spec.screen_top + spec.screen_height - 40;

        // Contain scales 304x1600 to ~119x628 centered horizontally, leaving
        // the neutral dark backdrop on the left/right edges inside the screen.
        assert_eq!(
            *contain.get_pixel(
                spec.screen_left + 10,
                spec.screen_top + spec.screen_height / 2
            ),
            SCREEN_BACKDROP
        );
        assert_eq!(*contain.get_pixel(cx, top_probe_y), top_red);
        assert_eq!(*contain.get_pixel(cx, bottom_probe_y), bottom_blue);

        // CoverTop fills full screen width and anchors at y=0 (rows 0..628, all red).
        assert_eq!(
            *cover_top.get_pixel(spec.screen_left + 10, top_probe_y),
            top_red
        );
        assert_eq!(*cover_top.get_pixel(cx, top_probe_y), top_red);
        assert_eq!(*cover_top.get_pixel(cx, bottom_probe_y), top_red);

        // Cover centers vertically (rows ~486..1114), so top is red and bottom is blue.
        assert_eq!(
            *cover.get_pixel(spec.screen_left + 10, top_probe_y),
            top_red
        );
        assert_eq!(*cover.get_pixel(cx, top_probe_y), top_red);
        assert_eq!(*cover.get_pixel(cx, bottom_probe_y), bottom_blue);
    }

    #[test]
    fn invalid_preset_ids_and_missing_paths_return_typed_errors() {
        assert!(DeviceMockupPreset::from_id("unknown-device").is_none());
        assert!(DeviceMockupPreset::from_id("").is_none());
        assert_eq!(
            DeviceMockupPreset::from_id("phone-portrait"),
            Some(DeviceMockupPreset::PhonePortrait)
        );
        assert_eq!(
            DeviceMockupPreset::from_id("tablet-landscape"),
            Some(DeviceMockupPreset::TabletLandscape)
        );
        assert_eq!(
            DeviceMockupPreset::from_id("browser-window"),
            Some(DeviceMockupPreset::BrowserWindow)
        );

        let dir = tempfile::tempdir().expect("temp dir");
        let missing_input = dir.path().join("does-not-exist.png");
        let out = dir.path().join("out.png");
        let err = render_image_file_mockup(
            &missing_input,
            DeviceMockupPreset::PhonePortrait,
            MockupFitMode::CoverTop,
            &out,
        )
        .unwrap_err();
        assert!(matches!(err, RenderError::SourceDecodeFailed { .. }));
        assert!(!out.exists());

        let empty_img = RgbaImage::new(0, 10);
        let empty_err = render_image_in_mockup(
            &empty_img,
            DeviceMockupPreset::BrowserWindow,
            MockupFitMode::Contain,
        )
        .unwrap_err();
        assert!(matches!(empty_err, RenderError::Invalid(_)));
    }

    #[test]
    fn render_project_mockup_respects_crop_annotations_and_memory_budget() {
        let dir = tempfile::tempdir().expect("temp dir");
        // 304x800 image: top half yellow, bottom half cyan.
        let src = RgbaImage::from_fn(304, 800, |_, y| {
            if y < 400 {
                Rgba([240, 220, 20, 255])
            } else {
                Rgba([20, 210, 230, 255])
            }
        });
        let mut doc = write_test_project(dir.path(), vec![(304, 800, src)]);
        // Crop to bottom cyan region only (y=400..800) and place a red rectangle
        // inside that cropped region.
        doc.crop = Some(CropRect {
            x: 0,
            y: 400,
            width: 304,
            height: 400,
        });
        doc.annotations.push(Annotation {
            id: Uuid::new_v4(),
            annotation_type: AnnotationType::Rectangle,
            geometry: AnnotationGeometry {
                x: 60.0,
                y: 500.0,
                width: 184.0,
                height: 200.0,
                points: None,
                rotation: 0.0,
            },
            style: AnnotationStyle {
                color: "#ff0000".into(),
                stroke_width: 4.0,
                fill_color: Some("#ff0000".into()),
                font_size: None,
                opacity: 1.0,
                blur_radius: 0.0,
                pixelate_block_size: 1.0,
            },
            text: None,
            z_order: 0,
            visible: true,
        });
        project::save_project(&doc, dir.path()).expect("save updated project");

        let spec = DeviceMockupPreset::PhonePortrait.spec();
        let cx = spec.screen_left + spec.screen_width / 2;
        let cy = spec.screen_top + spec.screen_height / 2;

        let out_with_ann = dir.path().join("exports/with-ann.png");
        let res = render_project_mockup(
            &doc,
            dir.path(),
            DeviceMockupPreset::PhonePortrait,
            MockupFitMode::CoverTop,
            true,
            &out_with_ann,
            64 * 1024 * 1024,
        )
        .expect("project mockup with annotations");
        assert_eq!((res.width, res.height), (400, 800));
        assert_eq!(res.mockup_id, "phone-portrait");
        let img_ann = image::open(&out_with_ann).unwrap().into_rgba8();
        assert_eq!(*img_ann.get_pixel(cx, cy), Rgba([255, 0, 0, 255]));
        // Outside red box but inside cropped cyan area:
        assert_eq!(
            *img_ann.get_pixel(spec.screen_left + 16, spec.screen_top + 24),
            Rgba([20, 210, 230, 255])
        );

        let out_no_ann = dir.path().join("exports/no-ann.png");
        render_project_mockup(
            &doc,
            dir.path(),
            DeviceMockupPreset::PhonePortrait,
            MockupFitMode::CoverTop,
            false,
            &out_no_ann,
            64 * 1024 * 1024,
        )
        .expect("project mockup without annotations");
        let img_no_ann = image::open(&out_no_ann).unwrap().into_rgba8();
        assert_eq!(*img_no_ann.get_pixel(cx, cy), Rgba([20, 210, 230, 255]));

        // Impossibly small memory budget returns MemoryBudgetExceeded.
        let out_oob = dir.path().join("exports/oob.png");
        let budget_err = render_project_mockup(
            &doc,
            dir.path(),
            DeviceMockupPreset::PhonePortrait,
            MockupFitMode::CoverTop,
            true,
            &out_oob,
            1024,
        )
        .unwrap_err();
        assert!(matches!(budget_err, RenderError::MemoryBudgetExceeded(_)));
        assert!(!out_oob.exists());
    }

    #[test]
    fn render_project_mockup_streams_tall_project_without_full_canvas_buffer() {
        let dir = tempfile::tempdir().expect("temp dir");
        // 10 sources stacked vertically: 304 x 8000 total canvas (800 px each).
        let sources: Vec<_> = (0..10)
            .map(|i| {
                let color = if i == 0 {
                    Rgba([20, 180, 90, 255])
                } else {
                    Rgba([40, 40, 200, 255])
                };
                (304, 800, RgbaImage::from_pixel(304, 800, color))
            })
            .collect();
        let doc = write_test_project(dir.path(), sources);
        let out = dir.path().join("tall-mockup.png");
        let result = render_project_mockup(
            &doc,
            dir.path(),
            DeviceMockupPreset::PhonePortrait,
            MockupFitMode::CoverTop,
            false,
            &out,
            16 * 1024 * 1024,
        )
        .expect("tall project mockup");
        assert_eq!((result.width, result.height), (400, 800));
        let rendered = image::open(&out).unwrap().into_rgba8();
        let spec = DeviceMockupPreset::PhonePortrait.spec();
        assert_eq!(
            *rendered.get_pixel(
                spec.screen_left + spec.screen_width / 2,
                spec.screen_top + spec.screen_height / 2
            ),
            Rgba([20, 180, 90, 255])
        );
    }
}
