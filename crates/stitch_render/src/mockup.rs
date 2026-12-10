use std::path::{Path, PathBuf};

use image::{imageops::FilterType, Rgba, RgbaImage};
use stitch_core::types::ProjectDocument;
use tiny_skia::{
    BlendMode, Color, FillRule, GradientStop, LinearGradient, Paint, Path as TinyPath, PathBuilder,
    Pixmap, Point, SpreadMode, Stroke, Transform,
};
use uuid::Uuid;

use crate::annotations::{
    reserve_shared_budget, shared_byte_budget, validate_annotations_for_render,
    ByteBudgetReservation, SharedByteBudget,
};
use crate::error::RenderError;
use crate::preview::{
    cleanup_revisioned_previews, preview_composite_options,
    render_preview_image_for_view_cancellable, scaled_dimension,
};
use crate::tiled_canvas::{
    atomic_save_png, blend_pixel, build_layout, document_view, rgba_bytes, validate_render_request,
    ViewRect,
};

/// Clean neutral dark backdrop used behind letterboxed (`Contain`) and
/// semi-transparent screen content.
const SCREEN_BACKDROP: Rgba<u8> = Rgba([18, 22, 30, 255]);

/// Max intermediate axis length before `Cover`/`CoverTop` pre-crops source
/// pixels before running Lanczos3 resampling.
const MAX_DIRECT_RESIZE_AXIS: u32 = 4096;

/// Max intermediate preview axis length when rendering a stitched project for
/// a device mockup before cropping to the visible `Cover`/`CoverTop` window.
const MAX_FULL_VIEW_PREVIEW_AXIS: u32 = 2048;

/// Maximum pixel dimension for interactive mockup previews returned to the UI.
pub const MAX_MOCKUP_PREVIEW_DIMENSION: u32 = 800;

/// Cubic Bezier handle factor for circular quarter-arcs (`4/3 * (sqrt(2) - 1)`).
const ARC_KAPPA: f32 = 0.552_284_8;

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum DeviceMockupPreset {
    PhonePortrait,
    TabletLandscape,
    BrowserWindow,
    DesktopLaptop,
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
    pub fn all() -> &'static [Self] {
        &[
            Self::PhonePortrait,
            Self::TabletLandscape,
            Self::BrowserWindow,
            Self::DesktopLaptop,
        ]
    }

    pub fn from_id(id: &str) -> Option<Self> {
        match id {
            "phone-portrait" => Some(Self::PhonePortrait),
            "tablet-landscape" => Some(Self::TabletLandscape),
            "browser-window" => Some(Self::BrowserWindow),
            "desktop-laptop" => Some(Self::DesktopLaptop),
            _ => None,
        }
    }

    pub fn id(&self) -> &'static str {
        match self {
            Self::PhonePortrait => "phone-portrait",
            Self::TabletLandscape => "tablet-landscape",
            Self::BrowserWindow => "browser-window",
            Self::DesktopLaptop => "desktop-laptop",
        }
    }

    pub fn frame_dimensions(&self) -> (u32, u32) {
        match self {
            Self::PhonePortrait => (800, 1600),
            Self::TabletLandscape => (1600, 1120),
            Self::BrowserWindow => (1600, 1120),
            Self::DesktopLaptop => (1800, 1160),
        }
    }

    pub fn spec(&self) -> DeviceMockupSpec {
        match self {
            Self::PhonePortrait => DeviceMockupSpec {
                screen_left: 56,
                screen_top: 56,
                screen_width: 688,
                screen_height: 1488,
                corner_radius: 68,
                fit: MockupFitMode::default(),
            },
            Self::TabletLandscape => DeviceMockupSpec {
                screen_left: 64,
                screen_top: 64,
                screen_width: 1472,
                screen_height: 992,
                corner_radius: 36,
                fit: MockupFitMode::default(),
            },
            Self::BrowserWindow => DeviceMockupSpec {
                screen_left: 48,
                screen_top: 112,
                screen_width: 1504,
                screen_height: 960,
                corner_radius: 16,
                fit: MockupFitMode::default(),
            },
            Self::DesktopLaptop => DeviceMockupSpec {
                screen_left: 188,
                screen_top: 72,
                screen_width: 1424,
                screen_height: 890,
                corner_radius: 18,
                fit: MockupFitMode::default(),
            },
        }
    }
}

/// Composites an in-memory RGBA image inside the transparent screen cutout of
/// `preset`'s procedurally rendered vector studio frame.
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

    let spec = preset.spec();
    let (frame_w, frame_h) = preset.frame_dimensions();
    let mut frame = render_preset_frame(preset, frame_w, frame_h, &spec)?;
    validate_frame_bounds(&frame, &spec)?;

    let screen = render_screen_content(content, &spec, fit, None)?;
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
    render_project_mockup_cancellable(
        doc,
        project_dir,
        preset,
        fit,
        include_annotations,
        output_path,
        memory_budget_bytes,
        || false,
    )
}

/// Cancellable variant of [`render_project_mockup`] that enforces shared
/// `ByteBudgetReservation` accounting across frame, preview, and resize scratch.
#[expect(
    clippy::too_many_arguments,
    reason = "mockup export keeps document, preset, fit, budget, and cancellation explicit"
)]
pub fn render_project_mockup_cancellable<C>(
    doc: &ProjectDocument,
    project_dir: &Path,
    preset: DeviceMockupPreset,
    fit: MockupFitMode,
    include_annotations: bool,
    output_path: &Path,
    memory_budget_bytes: usize,
    mut is_cancelled: C,
) -> Result<MockupRenderResult, RenderError>
where
    C: FnMut() -> bool,
{
    validate_output_path(output_path)?;
    let (frame_w, frame_h) = preset.frame_dimensions();
    let spec = preset.spec();
    let frame = render_project_mockup_buffer(
        doc,
        project_dir,
        preset,
        frame_w,
        frame_h,
        &spec,
        fit,
        include_annotations,
        memory_budget_bytes,
        &mut is_cancelled,
    )?;
    if is_cancelled() {
        return Err(RenderError::Cancelled);
    }
    atomic_save_png(&frame, output_path)?;
    Ok(MockupRenderResult {
        output_path: output_path.to_path_buf(),
        width: frame.width(),
        height: frame.height(),
        mockup_id: preset.id().to_owned(),
    })
}

/// Renders a bounded interactive mockup preview PNG (clamped to
/// [`MAX_MOCKUP_PREVIEW_DIMENSION`] pixels on its longest edge) under
/// `project_dir/previews/`.
pub fn render_project_mockup_preview(
    doc: &ProjectDocument,
    project_dir: &Path,
    preset: DeviceMockupPreset,
    fit: MockupFitMode,
    include_annotations: bool,
    max_dimension: u32,
    memory_budget_bytes: usize,
) -> Result<MockupRenderResult, RenderError> {
    render_project_mockup_preview_cancellable(
        doc,
        project_dir,
        preset,
        fit,
        include_annotations,
        max_dimension,
        memory_budget_bytes,
        || false,
    )
}

/// Cancellable variant of [`render_project_mockup_preview`].
#[expect(
    clippy::too_many_arguments,
    reason = "mockup preview keeps document, preset, fit, max dimension, budget, and cancellation explicit"
)]
pub fn render_project_mockup_preview_cancellable<C>(
    doc: &ProjectDocument,
    project_dir: &Path,
    preset: DeviceMockupPreset,
    fit: MockupFitMode,
    include_annotations: bool,
    max_dimension: u32,
    memory_budget_bytes: usize,
    mut is_cancelled: C,
) -> Result<MockupRenderResult, RenderError>
where
    C: FnMut() -> bool,
{
    if max_dimension == 0 {
        return Err(RenderError::invalid(
            "mockup preview maximum dimension must be greater than zero",
        ));
    }
    let clamped_max = max_dimension.min(MAX_MOCKUP_PREVIEW_DIMENSION);
    let (base_w, base_h) = preset.frame_dimensions();
    let preview_scale = (f64::from(clamped_max) / f64::from(base_w.max(base_h))).min(1.0);
    let target_w = scaled_dimension(base_w, preview_scale);
    let target_h = scaled_dimension(base_h, preview_scale);
    let spec = scale_spec(&preset.spec(), base_w, base_h, target_w, target_h);

    let frame = render_project_mockup_buffer(
        doc,
        project_dir,
        preset,
        target_w,
        target_h,
        &spec,
        fit,
        include_annotations,
        memory_budget_bytes,
        &mut is_cancelled,
    )?;
    if is_cancelled() {
        return Err(RenderError::Cancelled);
    }

    let revision = Uuid::new_v4();
    let file_name = format!("mockup_preview_{}_{revision}.png", preset.id());
    let preview_path = project_dir.join("previews").join(&file_name);
    atomic_save_png(&frame, &preview_path)?;
    cleanup_revisioned_previews(project_dir, "mockup_preview_", &file_name, 4);
    Ok(MockupRenderResult {
        output_path: preview_path,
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

#[expect(
    clippy::too_many_arguments,
    reason = "shared mockup pipeline keeps target frame size, scaled spec, budget, and cancellation explicit"
)]
fn render_project_mockup_buffer(
    doc: &ProjectDocument,
    project_dir: &Path,
    preset: DeviceMockupPreset,
    frame_w: u32,
    frame_h: u32,
    spec: &DeviceMockupSpec,
    fit: MockupFitMode,
    include_annotations: bool,
    memory_budget_bytes: usize,
    is_cancelled: &mut dyn FnMut() -> bool,
) -> Result<RgbaImage, RenderError> {
    if is_cancelled() {
        return Err(RenderError::Cancelled);
    }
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

    let frame_bytes = rgba_bytes(frame_w, frame_h)?;
    let screen_bytes = rgba_bytes(spec.screen_width, spec.screen_height)?;
    let mockup_bytes = frame_bytes.checked_add(screen_bytes).ok_or_else(|| {
        RenderError::Overflow("mockup buffer size overflows this platform".into())
    })?;
    if mockup_bytes > memory_budget_bytes {
        return Err(RenderError::MemoryBudgetExceeded(format!(
            "mockup frame requires {mockup_bytes} bytes, exceeding the {memory_budget_bytes}-byte budget"
        )));
    }

    let budget = shared_byte_budget(memory_budget_bytes);
    // Reserve the frame footprint upfront so preview rendering and resize
    // scratch strictly operate within the remaining budget.
    let _frame_reservation = reserve_mockup_budget(&budget, frame_bytes, "mockup frame")?;
    let preview_budget = memory_budget_bytes.saturating_sub(frame_bytes);

    let (render_view, scale) = select_project_preview_view_and_scale(
        full_view,
        spec,
        fit,
        include_annotations && options.enable_annotations && !doc.annotations.is_empty(),
        preview_budget,
    )?;

    let rendered_content = render_preview_image_for_view_cancellable(
        doc,
        project_dir,
        &layout,
        render_view,
        full_view,
        scale,
        &options,
        include_annotations,
        preview_budget,
        is_cancelled,
    )?;
    if is_cancelled() {
        return Err(RenderError::Cancelled);
    }

    let content_bytes = rgba_bytes(rendered_content.width(), rendered_content.height())?;
    let content_reservation =
        reserve_mockup_budget(&budget, content_bytes, "mockup rendered content")?;
    let screen_reservation = reserve_mockup_budget(&budget, screen_bytes, "mockup screen")?;

    let screen = render_screen_content(&rendered_content, spec, fit, Some(&budget))?;
    drop(rendered_content);
    drop(content_reservation);

    if is_cancelled() {
        return Err(RenderError::Cancelled);
    }

    let mut frame = render_preset_frame(preset, frame_w, frame_h, spec)?;
    validate_frame_bounds(&frame, spec)?;
    composite_screen_into_frame(&mut frame, &screen, spec);
    drop(screen);
    drop(screen_reservation);

    Ok(frame)
}

fn reserve_mockup_budget(
    budget: &SharedByteBudget,
    bytes: usize,
    label: &str,
) -> Result<ByteBudgetReservation, RenderError> {
    reserve_shared_budget(budget, bytes).ok_or_else(|| {
        RenderError::MemoryBudgetExceeded(format!(
            "{label} requires {bytes} bytes in the mockup memory budget"
        ))
    })
}

fn scale_spec(
    base: &DeviceMockupSpec,
    base_w: u32,
    base_h: u32,
    target_w: u32,
    target_h: u32,
) -> DeviceMockupSpec {
    let sx = f64::from(target_w) / f64::from(base_w.max(1));
    let sy = f64::from(target_h) / f64::from(base_h.max(1));
    let left = ((f64::from(base.screen_left) * sx).round() as u32).min(target_w.saturating_sub(1));
    let top = ((f64::from(base.screen_top) * sy).round() as u32).min(target_h.saturating_sub(1));
    let width = ((f64::from(base.screen_width) * sx).round() as u32)
        .clamp(1, target_w.saturating_sub(left).max(1));
    let height = ((f64::from(base.screen_height) * sy).round() as u32)
        .clamp(1, target_h.saturating_sub(top).max(1));
    let corner_radius = ((f64::from(base.corner_radius) * sx.min(sy)).round() as u32)
        .min(width / 2)
        .min(height / 2);
    DeviceMockupSpec {
        screen_left: left,
        screen_top: top,
        screen_width: width,
        screen_height: height,
        corner_radius,
        fit: base.fit,
    }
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

/// Procedurally renders a high-DPI studio device frame via `tiny-skia` with a
/// true transparent rounded cutout over `spec`, eliminating raster placeholder
/// color bleed.
fn render_preset_frame(
    preset: DeviceMockupPreset,
    target_w: u32,
    target_h: u32,
    spec: &DeviceMockupSpec,
) -> Result<RgbaImage, RenderError> {
    let Some(mut pixmap) = Pixmap::new(target_w, target_h) else {
        return Err(RenderError::invalid(format!(
            "mockup frame dimensions {target_w}x{target_h} are unsupported"
        )));
    };
    let (base_w, base_h) = preset.frame_dimensions();
    let transform = Transform::from_scale(
        target_w as f32 / base_w as f32,
        target_h as f32 / base_h as f32,
    );

    match preset {
        DeviceMockupPreset::PhonePortrait => draw_phone_portrait_frame(&mut pixmap, transform),
        DeviceMockupPreset::TabletLandscape => draw_tablet_landscape_frame(&mut pixmap, transform),
        DeviceMockupPreset::BrowserWindow => draw_browser_window_frame(&mut pixmap, transform),
        DeviceMockupPreset::DesktopLaptop => draw_desktop_laptop_frame(&mut pixmap, transform),
    }

    // Punch a crisp, anti-aliased transparent cutout matching `spec` exactly in
    // target pixel coordinates so there is zero placeholder bleed or subpixel
    // offset between the frame bezel and the composited screen.
    if let Some(screen_path) = rounded_rect_path(
        spec.screen_left as f32,
        spec.screen_top as f32,
        spec.screen_width as f32,
        spec.screen_height as f32,
        spec.corner_radius as f32,
    ) {
        let mut clear_paint = Paint {
            blend_mode: BlendMode::Clear,
            anti_alias: true,
            ..Paint::default()
        };
        clear_paint.set_color_rgba8(0, 0, 0, 0);
        pixmap.fill_path(
            &screen_path,
            &clear_paint,
            FillRule::Winding,
            Transform::identity(),
            None,
        );
    }

    Ok(pixmap_to_rgba_image(&pixmap))
}

fn pixmap_to_rgba_image(pixmap: &Pixmap) -> RgbaImage {
    let mut image = RgbaImage::new(pixmap.width(), pixmap.height());
    for (dst, src) in image.pixels_mut().zip(pixmap.pixels()) {
        let c = src.demultiply();
        *dst = Rgba([c.red(), c.green(), c.blue(), c.alpha()]);
    }
    image
}

fn draw_phone_portrait_frame(pixmap: &mut Pixmap, transform: Transform) {
    // Soft studio drop shadow staying strictly inside 800x1600 transparent bounds.
    draw_soft_drop_shadow(
        pixmap, 26.0, 22.0, 748.0, 1552.0, [98.0; 4], 10.0, 14.0, transform,
    );

    // Side metallic hardware buttons strictly outside the chassis bezel.
    let button_stops = vec![
        GradientStop::new(0.0, Color::from_rgba8(96, 104, 118, 255)),
        GradientStop::new(0.5, Color::from_rgba8(62, 68, 80, 255)),
        GradientStop::new(1.0, Color::from_rgba8(40, 45, 54, 255)),
    ];
    for &(bx, by, bw, bh) in &[
        (20.0, 240.0, 7.0, 48.0),
        (20.0, 326.0, 7.0, 102.0),
        (20.0, 452.0, 7.0, 102.0),
        (773.0, 356.0, 7.0, 148.0),
    ] {
        fill_rounded_gradient(
            pixmap,
            bx,
            by,
            bw,
            bh,
            [3.0; 4],
            Point::from_xy(bx, by),
            Point::from_xy(bx, by + bh),
            button_stops.clone(),
            transform,
        );
    }

    // Outer titanium chassis shell.
    fill_rounded_gradient(
        pixmap,
        26.0,
        22.0,
        748.0,
        1552.0,
        [98.0; 4],
        Point::from_xy(26.0, 22.0),
        Point::from_xy(774.0, 1574.0),
        vec![
            GradientStop::new(0.0, Color::from_rgba8(82, 90, 105, 255)),
            GradientStop::new(0.32, Color::from_rgba8(46, 52, 63, 255)),
            GradientStop::new(0.68, Color::from_rgba8(64, 71, 84, 255)),
            GradientStop::new(1.0, Color::from_rgba8(32, 36, 45, 255)),
        ],
        transform,
    );
    stroke_rounded(
        pixmap,
        27.0,
        23.0,
        746.0,
        1550.0,
        [97.0; 4],
        2.0,
        [140, 152, 174, 130],
        transform,
    );

    // Inner obsidian glass bezel.
    fill_rounded_gradient(
        pixmap,
        35.0,
        31.0,
        730.0,
        1534.0,
        [89.0; 4],
        Point::from_xy(35.0, 31.0),
        Point::from_xy(35.0, 1565.0),
        vec![
            GradientStop::new(0.0, Color::from_rgba8(24, 28, 36, 255)),
            GradientStop::new(0.5, Color::from_rgba8(14, 16, 22, 255)),
            GradientStop::new(1.0, Color::from_rgba8(18, 21, 28, 255)),
        ],
        transform,
    );
    stroke_rounded(
        pixmap,
        36.0,
        32.0,
        728.0,
        1532.0,
        [88.0; 4],
        1.5,
        [255, 255, 255, 28],
        transform,
    );

    // Subtle recessed earpiece slit & camera lens in the top bezel strip
    // (y = 38..46, strictly above screen_top = 56).
    fill_rounded_solid(
        pixmap,
        352.0,
        38.5,
        96.0,
        7.0,
        [3.5; 4],
        [36, 41, 51, 255],
        transform,
    );
    stroke_rounded(
        pixmap,
        352.5,
        39.0,
        95.0,
        6.0,
        [3.0; 4],
        1.0,
        [70, 78, 94, 110],
        transform,
    );
    fill_circle(pixmap, 474.0, 42.0, 4.5, [22, 27, 36, 255], transform);
    fill_circle(pixmap, 474.0, 42.0, 2.5, [28, 56, 82, 255], transform);
    fill_circle(pixmap, 472.8, 40.8, 0.9, [130, 185, 225, 190], transform);

    // Hairline recessed screen lip immediately outside the cutout.
    stroke_rounded(
        pixmap,
        55.0,
        55.0,
        690.0,
        1490.0,
        [69.0; 4],
        1.5,
        [0, 0, 0, 120],
        transform,
    );
}

fn draw_tablet_landscape_frame(pixmap: &mut Pixmap, transform: Transform) {
    draw_soft_drop_shadow(
        pixmap, 24.0, 20.0, 1552.0, 1076.0, [72.0; 4], 10.0, 14.0, transform,
    );

    // Top-right volume & side power hardware buttons strictly outside chassis.
    for &(bx, by, bw, bh) in &[
        (1378.0, 14.0, 72.0, 7.0),
        (1464.0, 14.0, 72.0, 7.0),
        (1575.0, 96.0, 7.0, 72.0),
    ] {
        fill_rounded_solid(
            pixmap,
            bx,
            by,
            bw,
            bh,
            [3.0; 4],
            [68, 75, 88, 255],
            transform,
        );
    }

    // Brushed space-gray aluminum outer chassis.
    fill_rounded_gradient(
        pixmap,
        24.0,
        20.0,
        1552.0,
        1076.0,
        [72.0; 4],
        Point::from_xy(24.0, 20.0),
        Point::from_xy(1576.0, 1096.0),
        vec![
            GradientStop::new(0.0, Color::from_rgba8(88, 96, 110, 255)),
            GradientStop::new(0.35, Color::from_rgba8(52, 58, 70, 255)),
            GradientStop::new(0.7, Color::from_rgba8(72, 80, 94, 255)),
            GradientStop::new(1.0, Color::from_rgba8(38, 43, 52, 255)),
        ],
        transform,
    );
    stroke_rounded(
        pixmap,
        25.0,
        21.0,
        1550.0,
        1074.0,
        [71.0; 4],
        2.0,
        [152, 164, 186, 130],
        transform,
    );

    // Inner obsidian glass bezel.
    fill_rounded_gradient(
        pixmap,
        34.0,
        30.0,
        1532.0,
        1056.0,
        [62.0; 4],
        Point::from_xy(34.0, 30.0),
        Point::from_xy(34.0, 1086.0),
        vec![
            GradientStop::new(0.0, Color::from_rgba8(23, 27, 35, 255)),
            GradientStop::new(1.0, Color::from_rgba8(13, 15, 21, 255)),
        ],
        transform,
    );
    stroke_rounded(
        pixmap,
        35.0,
        31.0,
        1530.0,
        1054.0,
        [61.0; 4],
        1.5,
        [255, 255, 255, 26],
        transform,
    );

    // Centered landscape camera array strictly inside the top bezel (y = 46 < 64).
    fill_circle(pixmap, 800.0, 46.0, 6.0, [26, 31, 41, 255], transform);
    fill_circle(pixmap, 800.0, 46.0, 3.4, [30, 64, 92, 255], transform);
    fill_circle(pixmap, 798.7, 44.7, 1.1, [145, 200, 240, 190], transform);
    fill_circle(pixmap, 774.0, 46.0, 2.8, [26, 30, 39, 255], transform);

    stroke_rounded(
        pixmap,
        63.0,
        63.0,
        1474.0,
        994.0,
        [37.0; 4],
        1.5,
        [0, 0, 0, 120],
        transform,
    );
}

fn draw_browser_window_frame(pixmap: &mut Pixmap, transform: Transform) {
    draw_soft_drop_shadow(
        pixmap, 36.0, 28.0, 1528.0, 1056.0, [24.0; 4], 14.0, 18.0, transform,
    );

    // Dark studio browser shell.
    fill_rounded_gradient(
        pixmap,
        36.0,
        28.0,
        1528.0,
        1056.0,
        [24.0; 4],
        Point::from_xy(36.0, 28.0),
        Point::from_xy(36.0, 1084.0),
        vec![
            GradientStop::new(0.0, Color::from_rgba8(34, 38, 49, 255)),
            GradientStop::new(1.0, Color::from_rgba8(22, 25, 33, 255)),
        ],
        transform,
    );

    // Top chrome toolbar strip (y = 28..108, strictly above screen_top = 112).
    fill_rounded_gradient(
        pixmap,
        36.0,
        28.0,
        1528.0,
        80.0,
        [24.0, 24.0, 0.0, 0.0],
        Point::from_xy(36.0, 28.0),
        Point::from_xy(36.0, 108.0),
        vec![
            GradientStop::new(0.0, Color::from_rgba8(48, 54, 68, 255)),
            GradientStop::new(1.0, Color::from_rgba8(35, 40, 51, 255)),
        ],
        transform,
    );

    // Crisp toolbar bottom separator hairline.
    fill_rounded_solid(
        pixmap,
        36.0,
        107.0,
        1528.0,
        1.5,
        [0.0; 4],
        [62, 70, 88, 255],
        transform,
    );

    // Outer glass rim highlight.
    stroke_rounded(
        pixmap,
        36.75,
        28.75,
        1526.5,
        1054.5,
        [23.5; 4],
        1.5,
        [255, 255, 255, 38],
        transform,
    );

    // Traffic light window controls.
    for &(cx, fill, ring) in &[
        (76.0, [255, 95, 86, 255], [224, 68, 62, 255]),
        (106.0, [255, 189, 46, 255], [222, 161, 35, 255]),
        (136.0, [39, 201, 63, 255], [26, 171, 41, 255]),
    ] {
        fill_circle(pixmap, cx, 68.0, 9.5, ring, transform);
        fill_circle(pixmap, cx, 68.0, 8.2, fill, transform);
    }

    // Back / forward navigation chevrons.
    draw_chevron(pixmap, 184.0, 68.0, -5.5, [130, 140, 160, 220], transform);
    draw_chevron(pixmap, 212.0, 68.0, 5.5, [92, 100, 118, 175], transform);

    // Centered URL / omnibox pill.
    fill_rounded_solid(
        pixmap,
        480.0,
        48.0,
        640.0,
        40.0,
        [12.0; 4],
        [21, 24, 32, 255],
        transform,
    );
    stroke_rounded(
        pixmap,
        480.5,
        48.5,
        639.0,
        39.0,
        [11.5; 4],
        1.2,
        [62, 70, 88, 210],
        transform,
    );
    // Subtle lock glyph + address indicator inside omnibox.
    fill_rounded_solid(
        pixmap,
        742.0,
        66.0,
        10.0,
        8.0,
        [2.0; 4],
        [116, 128, 150, 210],
        transform,
    );
    stroke_rounded(
        pixmap,
        744.0,
        61.5,
        6.0,
        6.5,
        [3.0; 4],
        1.6,
        [116, 128, 150, 210],
        transform,
    );
    fill_rounded_solid(
        pixmap,
        762.0,
        65.0,
        96.0,
        6.0,
        [3.0; 4],
        [104, 115, 138, 185],
        transform,
    );

    // Subtle right-hand toolbar action indicators.
    for &(px, pw) in &[(1448.0, 24.0), (1486.0, 24.0), (1524.0, 16.0)] {
        fill_rounded_solid(
            pixmap,
            px,
            64.0,
            pw,
            8.0,
            [4.0; 4],
            [86, 95, 114, 180],
            transform,
        );
    }

    // Subtle inner viewport frame stroke right outside cutout.
    stroke_rounded(
        pixmap,
        47.0,
        111.0,
        1506.0,
        962.0,
        [17.0; 4],
        1.5,
        [10, 12, 16, 160],
        transform,
    );
}

fn draw_desktop_laptop_frame(pixmap: &mut Pixmap, transform: Transform) {
    // Soft floor contact shadow under laptop base deck (stays inside 1800x1160).
    for (step, &(pad_x, pad_y, alpha)) in [
        (26.0f32, 28.0f32, 8u8),
        (18.0, 20.0, 14),
        (10.0, 12.0, 22),
        (4.0, 6.0, 32),
        (0.0, 2.0, 44),
    ]
    .iter()
    .enumerate()
    {
        let y_shift = step as f32 * 1.2;
        fill_rounded_solid(
            pixmap,
            52.0 - pad_x,
            1060.0 - pad_y * 0.3 + y_shift,
            1696.0 + pad_x * 2.0,
            32.0 + pad_y,
            [24.0; 4],
            [8, 10, 15, alpha],
            transform,
        );
    }

    // Subtle drop shadow behind display lid.
    draw_soft_drop_shadow(
        pixmap,
        152.0,
        34.0,
        1496.0,
        966.0,
        [36.0, 36.0, 12.0, 12.0],
        10.0,
        10.0,
        transform,
    );

    // Anodized aluminum outer display lid.
    fill_rounded_gradient(
        pixmap,
        152.0,
        34.0,
        1496.0,
        966.0,
        [36.0, 36.0, 12.0, 12.0],
        Point::from_xy(152.0, 34.0),
        Point::from_xy(1648.0, 1000.0),
        vec![
            GradientStop::new(0.0, Color::from_rgba8(116, 125, 142, 255)),
            GradientStop::new(0.3, Color::from_rgba8(72, 79, 93, 255)),
            GradientStop::new(0.7, Color::from_rgba8(90, 98, 114, 255)),
            GradientStop::new(1.0, Color::from_rgba8(52, 57, 68, 255)),
        ],
        transform,
    );
    stroke_rounded(
        pixmap,
        153.0,
        35.0,
        1494.0,
        964.0,
        [35.0, 35.0, 11.0, 11.0],
        2.0,
        [190, 200, 218, 130],
        transform,
    );

    // Glossy obsidian display bezel.
    fill_rounded_gradient(
        pixmap,
        160.0,
        42.0,
        1480.0,
        950.0,
        [28.0, 28.0, 8.0, 8.0],
        Point::from_xy(160.0, 42.0),
        Point::from_xy(160.0, 992.0),
        vec![
            GradientStop::new(0.0, Color::from_rgba8(22, 26, 34, 255)),
            GradientStop::new(1.0, Color::from_rgba8(12, 14, 20, 255)),
        ],
        transform,
    );

    // Top bezel webcam (y = 56, strictly above screen_top = 72).
    fill_circle(pixmap, 900.0, 56.0, 5.5, [28, 33, 44, 255], transform);
    fill_circle(pixmap, 900.0, 56.0, 3.0, [26, 62, 88, 255], transform);
    fill_circle(pixmap, 898.8, 54.8, 1.0, [145, 205, 240, 195], transform);
    fill_circle(pixmap, 916.0, 56.0, 2.0, [48, 108, 84, 200], transform);

    // Rubber feet beneath the laptop base deck.
    for &fx in &[146.0f32, 1580.0] {
        fill_rounded_solid(
            pixmap,
            fx,
            1078.0,
            74.0,
            10.0,
            [5.0; 4],
            [22, 26, 34, 255],
            transform,
        );
    }

    // Dark clutch hinge barrel connecting display lid to base deck.
    fill_rounded_gradient(
        pixmap,
        560.0,
        990.0,
        680.0,
        22.0,
        [6.0; 4],
        Point::from_xy(560.0, 990.0),
        Point::from_xy(560.0, 1012.0),
        vec![
            GradientStop::new(0.0, Color::from_rgba8(16, 19, 25, 255)),
            GradientStop::new(0.5, Color::from_rgba8(44, 50, 62, 255)),
            GradientStop::new(1.0, Color::from_rgba8(14, 17, 23, 255)),
        ],
        transform,
    );

    // Tapered aluminum lower belly of laptop base deck.
    fill_rounded_gradient(
        pixmap,
        74.0,
        1038.0,
        1652.0,
        44.0,
        [4.0, 4.0, 28.0, 28.0],
        Point::from_xy(74.0, 1038.0),
        Point::from_xy(74.0, 1082.0),
        vec![
            GradientStop::new(0.0, Color::from_rgba8(104, 112, 128, 255)),
            GradientStop::new(0.45, Color::from_rgba8(62, 68, 80, 255)),
            GradientStop::new(1.0, Color::from_rgba8(34, 38, 47, 255)),
        ],
        transform,
    );

    // Brushed anodized aluminum upper base lip.
    fill_rounded_gradient(
        pixmap,
        52.0,
        1004.0,
        1696.0,
        42.0,
        [6.0, 6.0, 14.0, 14.0],
        Point::from_xy(52.0, 1004.0),
        Point::from_xy(1748.0, 1004.0),
        vec![
            GradientStop::new(0.0, Color::from_rgba8(102, 110, 125, 255)),
            GradientStop::new(0.18, Color::from_rgba8(162, 170, 186, 255)),
            GradientStop::new(0.5, Color::from_rgba8(184, 192, 208, 255)),
            GradientStop::new(0.82, Color::from_rgba8(162, 170, 186, 255)),
            GradientStop::new(1.0, Color::from_rgba8(102, 110, 125, 255)),
        ],
        transform,
    );
    // Specular highlight along top deck edge.
    fill_rounded_solid(
        pixmap,
        58.0,
        1004.5,
        1684.0,
        2.0,
        [1.0; 4],
        [255, 255, 255, 90],
        transform,
    );

    // Ergonomic recessed thumb opening notch centered on deck lip.
    fill_rounded_gradient(
        pixmap,
        790.0,
        1004.0,
        220.0,
        16.0,
        [0.0, 0.0, 10.0, 10.0],
        Point::from_xy(790.0, 1004.0),
        Point::from_xy(790.0, 1020.0),
        vec![
            GradientStop::new(0.0, Color::from_rgba8(56, 62, 74, 255)),
            GradientStop::new(1.0, Color::from_rgba8(98, 106, 122, 255)),
        ],
        transform,
    );

    // Hairline recessed screen lip immediately outside the cutout.
    stroke_rounded(
        pixmap,
        187.0,
        71.0,
        1426.0,
        892.0,
        [19.0; 4],
        1.5,
        [0, 0, 0, 125],
        transform,
    );
}

#[expect(
    clippy::too_many_arguments,
    reason = "soft multi-pass drop shadow helper keeps geometry, radii, spread, and transform explicit"
)]
fn draw_soft_drop_shadow(
    pixmap: &mut Pixmap,
    x: f32,
    y: f32,
    w: f32,
    h: f32,
    radii: [f32; 4],
    spread: f32,
    offset_y: f32,
    transform: Transform,
) {
    let layers = [
        (1.0f32, 5u8),
        (0.8, 8),
        (0.6, 12),
        (0.4, 17),
        (0.22, 22),
        (0.08, 28),
    ];
    for (factor, alpha) in layers {
        let pad = spread * factor;
        let dy = offset_y * factor;
        let expanded_radii = radii.map(|r| r + pad * 0.65);
        fill_rounded_solid(
            pixmap,
            x - pad,
            y - pad * 0.4 + dy,
            w + pad * 2.0,
            h + pad * 1.4,
            expanded_radii,
            [7, 10, 16, alpha],
            transform,
        );
    }
}

#[expect(
    clippy::too_many_arguments,
    reason = "vector rectangle solid helper keeps geometry, radii, color, and transform explicit"
)]
fn fill_rounded_solid(
    pixmap: &mut Pixmap,
    x: f32,
    y: f32,
    w: f32,
    h: f32,
    radii: [f32; 4],
    rgba: [u8; 4],
    transform: Transform,
) {
    let Some(path) = rounded_rect_radii_path(x, y, w, h, radii) else {
        return;
    };
    let mut paint = Paint {
        anti_alias: true,
        ..Paint::default()
    };
    paint.set_color_rgba8(rgba[0], rgba[1], rgba[2], rgba[3]);
    pixmap.fill_path(&path, &paint, FillRule::Winding, transform, None);
}

#[expect(
    clippy::too_many_arguments,
    reason = "vector rectangle gradient helper keeps geometry, radii, stops, and transform explicit"
)]
fn fill_rounded_gradient(
    pixmap: &mut Pixmap,
    x: f32,
    y: f32,
    w: f32,
    h: f32,
    radii: [f32; 4],
    start: Point,
    end: Point,
    stops: Vec<GradientStop>,
    transform: Transform,
) {
    let Some(path) = rounded_rect_radii_path(x, y, w, h, radii) else {
        return;
    };
    let Some(shader) =
        LinearGradient::new(start, end, stops, SpreadMode::Pad, Transform::identity())
    else {
        return;
    };
    let paint = Paint {
        shader,
        anti_alias: true,
        ..Paint::default()
    };
    pixmap.fill_path(&path, &paint, FillRule::Winding, transform, None);
}

#[expect(
    clippy::too_many_arguments,
    reason = "vector rectangle stroke helper keeps geometry, radii, stroke width, color, and transform explicit"
)]
fn stroke_rounded(
    pixmap: &mut Pixmap,
    x: f32,
    y: f32,
    w: f32,
    h: f32,
    radii: [f32; 4],
    stroke_width: f32,
    rgba: [u8; 4],
    transform: Transform,
) {
    let Some(path) = rounded_rect_radii_path(x, y, w, h, radii) else {
        return;
    };
    let mut paint = Paint {
        anti_alias: true,
        ..Paint::default()
    };
    paint.set_color_rgba8(rgba[0], rgba[1], rgba[2], rgba[3]);
    let stroke = Stroke {
        width: stroke_width,
        ..Stroke::default()
    };
    pixmap.stroke_path(&path, &paint, &stroke, transform, None);
}

fn fill_circle(
    pixmap: &mut Pixmap,
    cx: f32,
    cy: f32,
    radius: f32,
    rgba: [u8; 4],
    transform: Transform,
) {
    let mut builder = PathBuilder::new();
    builder.push_circle(cx, cy, radius);
    let Some(path) = builder.finish() else {
        return;
    };
    let mut paint = Paint {
        anti_alias: true,
        ..Paint::default()
    };
    paint.set_color_rgba8(rgba[0], rgba[1], rgba[2], rgba[3]);
    pixmap.fill_path(&path, &paint, FillRule::Winding, transform, None);
}

fn draw_chevron(
    pixmap: &mut Pixmap,
    cx: f32,
    cy: f32,
    dx: f32,
    rgba: [u8; 4],
    transform: Transform,
) {
    let mut builder = PathBuilder::new();
    builder.move_to(cx - dx * 0.5, cy - 6.5);
    builder.line_to(cx + dx * 0.5, cy);
    builder.line_to(cx - dx * 0.5, cy + 6.5);
    let Some(path) = builder.finish() else {
        return;
    };
    let mut paint = Paint {
        anti_alias: true,
        ..Paint::default()
    };
    paint.set_color_rgba8(rgba[0], rgba[1], rgba[2], rgba[3]);
    let stroke = Stroke {
        width: 2.2,
        ..Stroke::default()
    };
    pixmap.stroke_path(&path, &paint, &stroke, transform, None);
}

fn rounded_rect_path(x: f32, y: f32, w: f32, h: f32, radius: f32) -> Option<TinyPath> {
    rounded_rect_radii_path(x, y, w, h, [radius; 4])
}

/// Builds a clockwise rounded rectangle path with independent
/// `[top_left, top_right, bottom_right, bottom_left]` corner radii.
fn rounded_rect_radii_path(x: f32, y: f32, w: f32, h: f32, radii: [f32; 4]) -> Option<TinyPath> {
    if w <= 0.0 || h <= 0.0 {
        return None;
    }
    let max_r = (w * 0.5).min(h * 0.5);
    let r_tl = radii[0].clamp(0.0, max_r);
    let r_tr = radii[1].clamp(0.0, max_r);
    let r_br = radii[2].clamp(0.0, max_r);
    let r_bl = radii[3].clamp(0.0, max_r);
    let x1 = x + w;
    let y1 = y + h;

    let mut pb = PathBuilder::new();
    pb.move_to(x + r_tl, y);
    pb.line_to(x1 - r_tr, y);
    if r_tr > 0.0 {
        let k = r_tr * ARC_KAPPA;
        pb.cubic_to(x1 - r_tr + k, y, x1, y + r_tr - k, x1, y + r_tr);
    }
    pb.line_to(x1, y1 - r_br);
    if r_br > 0.0 {
        let k = r_br * ARC_KAPPA;
        pb.cubic_to(x1, y1 - r_br + k, x1 - r_br + k, y1, x1 - r_br, y1);
    }
    pb.line_to(x + r_bl, y1);
    if r_bl > 0.0 {
        let k = r_bl * ARC_KAPPA;
        pb.cubic_to(x + r_bl - k, y1, x, y1 - r_bl + k, x, y1 - r_bl);
    }
    pb.line_to(x, y + r_tl);
    if r_tl > 0.0 {
        let k = r_tl * ARC_KAPPA;
        pb.cubic_to(x, y + r_tl - k, x + r_tl - k, y, x + r_tl, y);
    }
    pb.close();
    pb.finish()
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
    budget: Option<&SharedByteBudget>,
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
            let _resized_reservation = if target_w == cw && target_h == ch {
                None
            } else if let Some(shared) = budget {
                let bytes = rgba_bytes(target_w, target_h)?;
                Some(reserve_mockup_budget(
                    shared,
                    bytes,
                    "mockup contain resize scratch",
                )?)
            } else {
                None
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
            } else {
                let direct_reservation =
                    if scaled_w <= MAX_DIRECT_RESIZE_AXIS && scaled_h <= MAX_DIRECT_RESIZE_AXIS {
                        match budget {
                            Some(shared) => {
                                let bytes = rgba_bytes(scaled_w, scaled_h)?;
                                reserve_shared_budget(shared, bytes).map(Some)
                            }
                            None => Some(None),
                        }
                    } else {
                        None
                    };

                if let Some(_reservation) = direct_reservation {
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
                    // Pre-crop extreme aspect-ratio inputs (or tight-budget cover
                    // renders) with Lanczos support padding so resize scratch stays bounded.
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
                    let sub_scaled_w = ((f64::from(sub_w) * scale).round() as u32).max(sw);
                    let sub_scaled_h = ((f64::from(sub_h) * scale).round() as u32).max(sh);
                    let _precrop_reservation = if let Some(shared) = budget {
                        let scratch = rgba_bytes(sub_w, sub_h)?
                            .checked_add(rgba_bytes(sub_scaled_w, sub_scaled_h)?)
                            .ok_or_else(|| {
                                RenderError::Overflow(
                                    "mockup pre-crop resize scratch overflows this platform".into(),
                                )
                            })?;
                        Some(reserve_mockup_budget(
                            shared,
                            scratch,
                            "mockup cover resize scratch",
                        )?)
                    } else {
                        None
                    };
                    let sub_image =
                        image::imageops::crop_imm(content, src_x0, src_y0, sub_w, sub_h).to_image();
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
    }

    Ok(screen)
}

/// Composites `screen` behind the procedural frame's transparent cutout using
/// Porter-Duff `frame OVER screen` in linear light so the anti-aliased rounded
/// bezel edge blends smoothly over screen content without dark seams or bleed.
fn composite_screen_into_frame(frame: &mut RgbaImage, screen: &RgbaImage, spec: &DeviceMockupSpec) {
    let sw = spec.screen_width;
    let sh = spec.screen_height;
    for ly in 0..sh {
        for lx in 0..sw {
            let fx = spec.screen_left + lx;
            let fy = spec.screen_top + ly;
            let frame_pixel = *frame.get_pixel(fx, fy);
            if frame_pixel[3] == 255 {
                continue;
            }
            if frame_pixel[3] == 0 {
                *frame.get_pixel_mut(fx, fy) = *screen.get_pixel(lx, ly);
                continue;
            }
            let mut pixel = *screen.get_pixel(lx, ly);
            blend_pixel(&mut pixel, frame_pixel);
            *frame.get_pixel_mut(fx, fy) = pixel;
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use stitch_core::project;
    use stitch_core::types::{
        Annotation, AnnotationGeometry, AnnotationStyle, AnnotationType, CompositionMode, CropRect,
        SourceAsset,
    };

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
    fn all_presets_composite_with_exact_frame_dimensions_and_transparent_cutout() {
        let presets = [
            (DeviceMockupPreset::PhonePortrait, 800, 1600),
            (DeviceMockupPreset::TabletLandscape, 1600, 1120),
            (DeviceMockupPreset::BrowserWindow, 1600, 1120),
            (DeviceMockupPreset::DesktopLaptop, 1800, 1160),
        ];
        assert_eq!(DeviceMockupPreset::all().len(), presets.len());
        let bright_magenta = Rgba([240, 32, 180, 255]);

        for (preset, expected_w, expected_h) in presets {
            assert_eq!(preset.frame_dimensions(), (expected_w, expected_h));
            let spec = preset.spec();
            let base_frame =
                render_preset_frame(preset, expected_w, expected_h, &spec).expect("render frame");
            assert_eq!(
                (base_frame.width(), base_frame.height()),
                (expected_w, expected_h)
            );

            // Outer canvas corner and screen center must both be genuinely
            // transparent on the uncomposited procedural frame.
            assert_eq!(base_frame.get_pixel(0, 0)[3], 0);
            let center_x = spec.screen_left + spec.screen_width / 2;
            let center_y = spec.screen_top + spec.screen_height / 2;
            assert_eq!(
                base_frame.get_pixel(center_x, center_y)[3],
                0,
                "screen cutout center for {} must be transparent",
                preset.id()
            );

            let content =
                RgbaImage::from_pixel(spec.screen_width, spec.screen_height, bright_magenta);
            let composited =
                render_image_in_mockup(&content, preset, MockupFitMode::CoverTop).expect("render");

            assert_eq!(
                (composited.width(), composited.height()),
                (expected_w, expected_h)
            );
            assert_eq!(
                *composited.get_pixel(center_x, center_y),
                bright_magenta,
                "center of {} screen must reflect input content",
                preset.id()
            );

            // Outer transparent corners and bezel regions remain untouched.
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
    fn rounded_corner_pixels_outside_radius_remain_unmodified_and_arc_antialiases() {
        let bright_green = Rgba([0, 255, 40, 255]);
        for &preset in DeviceMockupPreset::all() {
            let (fw, fh) = preset.frame_dimensions();
            let spec = preset.spec();
            let base_frame = render_preset_frame(preset, fw, fh, &spec).expect("render frame");
            let content =
                RgbaImage::from_pixel(spec.screen_width, spec.screen_height, bright_green);
            let composited =
                render_image_in_mockup(&content, preset, MockupFitMode::CoverTop).expect("render");

            // Top-left and bottom-right corner pixels lie strictly outside the
            // rounded screen radius and must stay bit-for-bit equal to bezel.
            assert_eq!(
                composited.get_pixel(spec.screen_left, spec.screen_top),
                base_frame.get_pixel(spec.screen_left, spec.screen_top),
                "corner pixel of {} must remain bezel outside radius",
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

            // At least one pixel in the top-left corner quadrant must carry
            // smooth anti-aliased blending between bezel and screen content.
            let mut blended_arc_pixels = 0usize;
            for ly in 0..spec.corner_radius {
                for lx in 0..spec.corner_radius {
                    let fx = spec.screen_left + lx;
                    let fy = spec.screen_top + ly;
                    let raw_a = base_frame.get_pixel(fx, fy)[3];
                    if raw_a > 0 && raw_a < 255 {
                        let out = *composited.get_pixel(fx, fy);
                        assert_eq!(out[3], 255, "composited AA arc must be opaque");
                        if out != bright_green && out != *base_frame.get_pixel(fx, fy) {
                            blended_arc_pixels += 1;
                        }
                    }
                }
            }
            assert!(
                blended_arc_pixels > 0,
                "expected anti-aliased rounded corner pixels for {}",
                preset.id()
            );
        }
    }

    #[test]
    fn contain_cover_and_cover_top_place_tall_two_tone_image_distinctly() {
        let preset = DeviceMockupPreset::PhonePortrait;
        let spec = preset.spec();
        let top_red = Rgba([220, 40, 40, 255]);
        let bottom_blue = Rgba([30, 90, 230, 255]);

        // Tall 688x3200 two-tone image: top half red (y < 1600), bottom half blue.
        let tall = RgbaImage::from_fn(
            688,
            3200,
            |_, y| {
                if y < 1600 {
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
        let top_probe_y = spec.screen_top + 80;
        let bottom_probe_y = spec.screen_top + spec.screen_height - 80;

        // Contain pillarboxes tall content with neutral dark backdrop on left/right.
        assert_eq!(
            *contain.get_pixel(
                spec.screen_left + 12,
                spec.screen_top + spec.screen_height / 2
            ),
            SCREEN_BACKDROP
        );
        assert_eq!(*contain.get_pixel(cx, top_probe_y), top_red);
        assert_eq!(*contain.get_pixel(cx, bottom_probe_y), bottom_blue);

        // CoverTop anchors at y=0 (rows 0..1488, all red).
        assert_eq!(
            *cover_top.get_pixel(spec.screen_left + 12, top_probe_y),
            top_red
        );
        assert_eq!(*cover_top.get_pixel(cx, top_probe_y), top_red);
        assert_eq!(*cover_top.get_pixel(cx, bottom_probe_y), top_red);

        // Cover centers vertically (rows ~856..2344): top red, bottom blue.
        assert_eq!(
            *cover.get_pixel(spec.screen_left + 12, top_probe_y),
            top_red
        );
        assert_eq!(*cover.get_pixel(cx, top_probe_y), top_red);
        assert_eq!(*cover.get_pixel(cx, bottom_probe_y), bottom_blue);
    }

    #[test]
    fn landscape_contain_and_cover_handle_wide_inputs_correctly() {
        let preset = DeviceMockupPreset::PhonePortrait;
        let spec = preset.spec();
        let left_amber = Rgba([230, 160, 20, 255]);
        let right_teal = Rgba([20, 170, 180, 255]);

        let wide = RgbaImage::from_fn(
            2400,
            600,
            |x, _| {
                if x < 1200 {
                    left_amber
                } else {
                    right_teal
                }
            },
        );

        let contain = render_image_in_mockup(&wide, preset, MockupFitMode::Contain).unwrap();
        let cover = render_image_in_mockup(&wide, preset, MockupFitMode::Cover).unwrap();

        let cx = spec.screen_left + spec.screen_width / 2;
        let cy = spec.screen_top + spec.screen_height / 2;

        // Contain letterboxes wide content vertically with SCREEN_BACKDROP above and below.
        assert_eq!(
            *contain.get_pixel(cx, spec.screen_top + 100),
            SCREEN_BACKDROP
        );
        assert_eq!(
            *contain.get_pixel(cx, spec.screen_top + spec.screen_height - 100),
            SCREEN_BACKDROP
        );
        assert_eq!(*contain.get_pixel(spec.screen_left + 40, cy), left_amber);
        assert_eq!(
            *contain.get_pixel(spec.screen_left + spec.screen_width - 40, cy),
            right_teal
        );

        // Cover scales height to fill 1488 and centers horizontally across the split.
        assert_eq!(
            *cover.get_pixel(spec.screen_left + 40, spec.screen_top + 100),
            left_amber
        );
        assert_eq!(
            *cover.get_pixel(
                spec.screen_left + spec.screen_width - 40,
                spec.screen_top + spec.screen_height - 100
            ),
            right_teal
        );
    }

    #[test]
    fn cover_precrop_handles_ultra_tall_input_above_direct_resize_axis() {
        let preset = DeviceMockupPreset::PhonePortrait;
        let spec = preset.spec();
        let red = Rgba([220, 30, 40, 255]);
        let green = Rgba([30, 200, 70, 255]);
        let blue = Rgba([40, 80, 220, 255]);

        // 344 x 2600 scales by 2x to 688 x 5200 (> MAX_DIRECT_RESIZE_AXIS = 4096),
        // exercising the Lanczos support pre-crop branch.
        let ultra_tall = RgbaImage::from_fn(344, 2600, |_, y| {
            if y < 900 {
                red
            } else if y < 1700 {
                green
            } else {
                blue
            }
        });

        let cover_top =
            render_image_in_mockup(&ultra_tall, preset, MockupFitMode::CoverTop).unwrap();
        let cover_center =
            render_image_in_mockup(&ultra_tall, preset, MockupFitMode::Cover).unwrap();

        let cx = spec.screen_left + spec.screen_width / 2;
        let cy = spec.screen_top + spec.screen_height / 2;
        assert_eq!(*cover_top.get_pixel(cx, cy), red);
        assert_eq!(*cover_center.get_pixel(cx, cy), green);
    }

    #[test]
    fn invalid_preset_ids_paths_and_render_image_file_mockup_behave_cleanly() {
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
        assert_eq!(
            DeviceMockupPreset::from_id("desktop-laptop"),
            Some(DeviceMockupPreset::DesktopLaptop)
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

        // Valid standalone file succeeds and writes an exact-dimension PNG.
        let valid_input = dir.path().join("input.png");
        let solid = Rgba([25, 190, 210, 255]);
        RgbaImage::from_pixel(640, 400, solid)
            .save(&valid_input)
            .expect("save valid input");
        let result = render_image_file_mockup(
            &valid_input,
            DeviceMockupPreset::DesktopLaptop,
            MockupFitMode::CoverTop,
            &out,
        )
        .expect("standalone file mockup should succeed");
        assert_eq!((result.width, result.height), (1800, 1160));
        assert_eq!(result.mockup_id, "desktop-laptop");
        let saved = image::open(&out).expect("open saved mockup").into_rgba8();
        let spec = DeviceMockupPreset::DesktopLaptop.spec();
        assert_eq!(
            *saved.get_pixel(
                spec.screen_left + spec.screen_width / 2,
                spec.screen_top + spec.screen_height / 2
            ),
            solid
        );

        // Empty output path and existing directory output path fail cleanly.
        let empty_out_err = render_image_file_mockup(
            &valid_input,
            DeviceMockupPreset::PhonePortrait,
            MockupFitMode::Contain,
            Path::new(""),
        )
        .unwrap_err();
        assert!(matches!(empty_out_err, RenderError::Invalid(_)));

        let dir_out_err = render_image_file_mockup(
            &valid_input,
            DeviceMockupPreset::PhonePortrait,
            MockupFitMode::Contain,
            dir.path(),
        )
        .unwrap_err();
        assert!(matches!(dir_out_err, RenderError::Io { .. }));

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
    fn render_project_mockup_respects_crop_annotations_budget_and_cancellation() {
        let dir = tempfile::tempdir().expect("temp dir");
        // 688x1600 image: top half yellow, bottom half cyan.
        let src = RgbaImage::from_fn(688, 1600, |_, y| {
            if y < 800 {
                Rgba([240, 220, 20, 255])
            } else {
                Rgba([20, 210, 230, 255])
            }
        });
        let mut doc = write_test_project(dir.path(), vec![(688, 1600, src)]);
        // Crop to bottom cyan region only (y=800..1600) and place a red rectangle
        // inside that cropped region.
        doc.crop = Some(CropRect {
            x: 0,
            y: 800,
            width: 688,
            height: 800,
        });
        doc.annotations.push(Annotation {
            id: Uuid::new_v4(),
            annotation_type: AnnotationType::Rectangle,
            geometry: AnnotationGeometry {
                x: 120.0,
                y: 1000.0,
                width: 448.0,
                height: 400.0,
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
        assert_eq!((res.width, res.height), (800, 1600));
        assert_eq!(res.mockup_id, "phone-portrait");
        let img_ann = image::open(&out_with_ann).unwrap().into_rgba8();
        assert_eq!(*img_ann.get_pixel(cx, cy), Rgba([255, 0, 0, 255]));
        // Outside red box but inside cropped cyan area:
        assert_eq!(
            *img_ann.get_pixel(spec.screen_left + 32, spec.screen_top + 96),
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

        // Zero budget returns Invalid.
        let out_zero = dir.path().join("exports/zero.png");
        let zero_err = render_project_mockup(
            &doc,
            dir.path(),
            DeviceMockupPreset::PhonePortrait,
            MockupFitMode::CoverTop,
            true,
            &out_zero,
            0,
        )
        .unwrap_err();
        assert!(matches!(zero_err, RenderError::Invalid(_)));
        assert!(!out_zero.exists());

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

        // Cancelled render stops cleanly without leaving output files.
        let out_cancelled = dir.path().join("exports/cancelled.png");
        let cancel_err = render_project_mockup_cancellable(
            &doc,
            dir.path(),
            DeviceMockupPreset::PhonePortrait,
            MockupFitMode::CoverTop,
            true,
            &out_cancelled,
            64 * 1024 * 1024,
            || true,
        )
        .unwrap_err();
        assert_eq!(cancel_err, RenderError::Cancelled);
        assert!(!out_cancelled.exists());
    }

    #[test]
    fn render_project_mockup_streams_tall_project_without_full_canvas_buffer() {
        let dir = tempfile::tempdir().expect("temp dir");
        // 10 sources stacked vertically: 688 x 16000 total canvas (1600 px each).
        let sources: Vec<_> = (0..10)
            .map(|i| {
                let color = if i == 0 {
                    Rgba([20, 180, 90, 255])
                } else {
                    Rgba([40, 40, 200, 255])
                };
                (688, 1600, RgbaImage::from_pixel(688, 1600, color))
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
        assert_eq!((result.width, result.height), (800, 1600));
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

    #[test]
    fn render_project_mockup_preview_writes_bounded_revisioned_png() {
        let dir = tempfile::tempdir().expect("temp dir");
        let src = RgbaImage::from_pixel(800, 500, Rgba([60, 140, 230, 255]));
        let doc = write_test_project(dir.path(), vec![(800, 500, src)]);

        let zero_err = render_project_mockup_preview(
            &doc,
            dir.path(),
            DeviceMockupPreset::DesktopLaptop,
            MockupFitMode::CoverTop,
            true,
            0,
            64 * 1024 * 1024,
        )
        .unwrap_err();
        assert!(matches!(zero_err, RenderError::Invalid(_)));

        let preview = render_project_mockup_preview(
            &doc,
            dir.path(),
            DeviceMockupPreset::DesktopLaptop,
            MockupFitMode::CoverTop,
            true,
            1200, // clamped to MAX_MOCKUP_PREVIEW_DIMENSION = 800
            64 * 1024 * 1024,
        )
        .expect("bounded mockup preview should succeed");
        assert!(preview.output_path.exists());
        assert_eq!(
            preview.width.max(preview.height),
            MAX_MOCKUP_PREVIEW_DIMENSION
        );
        assert_eq!(preview.mockup_id, "desktop-laptop");
        let img = image::open(&preview.output_path)
            .expect("decode preview")
            .into_rgba8();
        assert_eq!((img.width(), img.height()), (preview.width, preview.height));
    }
}
