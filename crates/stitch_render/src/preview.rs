use std::fs::{self, File};
use std::io::BufReader;
use std::path::{Path, PathBuf};
use std::time::SystemTime;

use image::{imageops::FilterType, Rgba, RgbaImage};
use stitch_core::floating::FloatingMaskPolicy;
use stitch_core::project;
use stitch_core::types::{
    above_source_overlap, FloatingControlMode, MaskRegion, ProjectDocument, SourceAsset,
};
use uuid::Uuid;

use crate::annotations::{
    render_annotations_with_assets_at_cancellable, validate_annotations_for_render,
    AnnotationAssetCache,
};
use crate::compositing::CompositeOptions;
use crate::error::RenderError;
use crate::tiled_canvas::{
    annotation_intersects_view, apply_border, apply_scaled_reconstruction_regions, atomic_save_png,
    blend_pixel, build_layout, build_reconstruction_regions_for_view,
    configure_streaming_png_decoder, document_view, effective_border_width,
    estimate_reconstruction_bytes_for_view, has_png_signature, normalize_png_row_rgba,
    project_sources, rectangles_intersect, rgba_bytes, seam_y_at, shifted_annotations,
    tone_mapped_row16_into, validate_render_request, validate_source_dimensions,
    validate_streaming_png_dimensions, CanvasLayout, PlacedSource, PlacementVisibility, ViewRect,
};

const PREVIEW_MAX_DIMENSION: u32 = 4096;
const PREVIEW_MEMORY_BUDGET: usize = 256 * 1024 * 1024;
const PREVIEW_CANCEL_CHECK_ROWS: u32 = 64;

pub fn render_preview(
    project_dir: &Path,
    max_dimension: u32,
) -> Result<(PathBuf, u32, u32), RenderError> {
    render_preview_with_options(project_dir, max_dimension, true, PREVIEW_MEMORY_BUDGET)
}

pub(crate) fn preview_composite_options(doc: &ProjectDocument) -> CompositeOptions {
    let mut options = CompositeOptions::default();
    if doc.floating_control_mode == FloatingControlMode::PreserveEverything {
        options.enable_floating_removal = false;
    }
    options
}

/// Render a document preview, optionally excluding annotations.
pub fn render_preview_with_options(
    project_dir: &Path,
    max_dimension: u32,
    include_annotations: bool,
    memory_budget_bytes: usize,
) -> Result<(PathBuf, u32, u32), RenderError> {
    if max_dimension == 0 {
        return Err(RenderError::invalid(
            "preview maximum dimension must be greater than zero",
        ));
    }
    if memory_budget_bytes == 0 {
        return Err(RenderError::invalid(
            "preview memory budget must be greater than zero",
        ));
    }
    let doc = project::load_project(project_dir)
        .map_err(|error| RenderError::invalid(format!("{error:?}")))?;
    let options = preview_composite_options(&doc);
    validate_render_request(&doc, &options)?;
    if include_annotations && options.enable_annotations {
        validate_annotations_for_render(&doc.annotations)?;
    }
    let layout = build_layout(&doc, &options)?;
    let view = document_view(&doc, &layout, &options)?;

    let maximum = max_dimension.min(PREVIEW_MAX_DIMENSION);
    let scale = (f64::from(maximum) / f64::from(view.width.max(view.height))).min(1.0);
    let preview = render_preview_image_for_view(
        &doc,
        project_dir,
        &layout,
        view,
        view,
        scale,
        &options,
        include_annotations,
        memory_budget_bytes,
    )?;
    let preview_width = preview.width();
    let preview_height = preview.height();

    // A stable filename is unsafe for Flutter's FileImage cache: a project
    // mutation can render new bytes at the same path while the UI continues
    // displaying the old decoded image. Revisioned paths also make racing
    // requests resolve deterministically at the widget layer.
    let revision = Uuid::new_v4();
    let file_name = format!("full_preview_{revision}.png");
    let preview_path = project_dir.join("previews").join(&file_name);
    atomic_save_png(&preview, &preview_path)?;
    cleanup_revisioned_previews(project_dir, "full_preview_", &file_name, 4);
    Ok((preview_path, preview_width, preview_height))
}

#[expect(
    clippy::too_many_arguments,
    reason = "bounded preview renderer keeps layout, crop view, scale, and budget explicit"
)]
pub(crate) fn render_preview_image_for_view(
    doc: &ProjectDocument,
    project_dir: &Path,
    layout: &CanvasLayout,
    view: ViewRect,
    full_view: ViewRect,
    scale: f64,
    options: &CompositeOptions,
    include_annotations: bool,
    memory_budget_bytes: usize,
) -> Result<RgbaImage, RenderError> {
    let mut never_cancelled = || false;
    render_preview_image_for_view_cancellable(
        doc,
        project_dir,
        layout,
        view,
        full_view,
        scale,
        options,
        include_annotations,
        memory_budget_bytes,
        &mut never_cancelled,
    )
}

#[expect(
    clippy::too_many_arguments,
    reason = "bounded preview renderer keeps layout, crop view, scale, budget, and cancellation explicit"
)]
pub(crate) fn render_preview_image_for_view_cancellable(
    doc: &ProjectDocument,
    project_dir: &Path,
    layout: &CanvasLayout,
    view: ViewRect,
    full_view: ViewRect,
    scale: f64,
    options: &CompositeOptions,
    include_annotations: bool,
    memory_budget_bytes: usize,
    is_cancelled: &mut dyn FnMut() -> bool,
) -> Result<RgbaImage, RenderError> {
    if is_cancelled() {
        return Err(RenderError::Cancelled);
    }
    if memory_budget_bytes == 0 {
        return Err(RenderError::invalid(
            "preview memory budget must be greater than zero",
        ));
    }
    if !scale.is_finite() || scale <= 0.0 {
        return Err(RenderError::invalid(
            "preview scale must be finite and greater than zero",
        ));
    }

    let preview_width = scaled_dimension(view.width, scale);
    let preview_height = scaled_dimension(view.height, scale);
    let preview_bytes = rgba_bytes(preview_width, preview_height)?;
    if preview_bytes > memory_budget_bytes {
        return Err(RenderError::MemoryBudgetExceeded(format!(
            "bounded preview requires {preview_bytes} bytes, exceeding its memory budget"
        )));
    }

    let is_sub_view = view.x != full_view.x
        || view.y != full_view.y
        || view.width != full_view.width
        || view.height != full_view.height;

    let sources = project_sources(project_dir, doc);
    let floating_policy = FloatingMaskPolicy::for_document(doc);
    let mut preview = RgbaImage::from_pixel(
        preview_width,
        preview_height,
        image::Rgba(options.background_color),
    );
    for placement in &layout.placements {
        if is_cancelled() {
            return Err(RenderError::Cancelled);
        }
        let (source, path) = sources.get(placement.source_index).ok_or_else(|| {
            RenderError::invalid(format!(
                "missing source path for index {}",
                placement.source_index
            ))
        })?;
        if is_sub_view
            && !rectangles_intersect(placement.x, placement.y, source.width, source.height, view)
        {
            continue;
        }
        let scaled_width = scaled_dimension(source.width, scale);
        let scaled_height = scaled_dimension(source.height, scale);
        let resized = decode_preview_source(
            source,
            path,
            scaled_width,
            scaled_height,
            preview_bytes,
            memory_budget_bytes,
            is_cancelled,
        )?;
        composite_scaled_source(
            &mut preview,
            &resized,
            source,
            placement,
            doc,
            layout,
            view,
            scale,
            options,
            &floating_policy,
        );
    }

    if is_cancelled() {
        return Err(RenderError::Cancelled);
    }
    let estimated_reconstruction_bytes = estimate_reconstruction_bytes_for_view(
        &sources,
        doc,
        layout,
        options,
        is_sub_view.then_some(view),
    )?;
    let estimated_peak = estimated_reconstruction_bytes
        .checked_mul(2)
        .and_then(|bytes| preview_bytes.checked_add(bytes))
        .ok_or_else(|| {
            RenderError::Overflow(
                "preview reconstruction memory estimate overflows this platform".into(),
            )
        })?;
    if estimated_peak > memory_budget_bytes {
        return Err(RenderError::MemoryBudgetExceeded(format!(
            "bounded preview reconstruction requires {estimated_peak} bytes, exceeding its memory budget"
        )));
    }
    let reconstruction = build_reconstruction_regions_for_view(
        &sources,
        doc,
        layout,
        options,
        is_sub_view.then_some(view),
        is_cancelled,
    )?;
    let reconstruction_bytes = reconstruction.iter().try_fold(0usize, |total, region| {
        rgba_bytes(region.pixels.width(), region.pixels.height()).and_then(|bytes| {
            total.checked_add(bytes).ok_or_else(|| {
                RenderError::Overflow(
                    "preview reconstruction memory estimate overflows this platform".into(),
                )
            })
        })
    })?;
    let reconstruction_peak = reconstruction_bytes
        .checked_mul(2)
        .and_then(|bytes| preview_bytes.checked_add(bytes))
        .ok_or_else(|| {
            RenderError::Overflow(
                "preview reconstruction memory estimate overflows this platform".into(),
            )
        })?;
    if reconstruction_peak > memory_budget_bytes {
        return Err(RenderError::MemoryBudgetExceeded(format!(
            "bounded preview reconstruction requires {reconstruction_peak} bytes, exceeding its memory budget"
        )));
    }
    apply_scaled_reconstruction_regions(&mut preview, &reconstruction, view, scale);
    drop(reconstruction);

    if include_annotations && options.enable_annotations && !doc.annotations.is_empty() {
        if is_cancelled() {
            return Err(RenderError::Cancelled);
        }
        let annotation_peak = preview_bytes.checked_mul(3).ok_or_else(|| {
            RenderError::Overflow(
                "preview annotation memory estimate overflows this platform".into(),
            )
        })?;
        if annotation_peak > memory_budget_bytes {
            return Err(RenderError::MemoryBudgetExceeded(format!(
                "bounded preview annotations require {annotation_peak} bytes, exceeding its memory budget"
            )));
        }
        let filtered;
        let active_annotations = if is_sub_view {
            filtered = doc
                .annotations
                .iter()
                .filter(|annotation| annotation_intersects_view(annotation, view))
                .cloned()
                .collect::<Vec<_>>();
            &filtered
        } else {
            &doc.annotations
        };
        if !active_annotations.is_empty() {
            let shifted = shifted_annotations(active_annotations, view.x, view.y);
            let annotation_cache_budget = memory_budget_bytes.saturating_sub(annotation_peak);
            render_annotations_with_assets_at_cancellable(
                &mut preview,
                &shifted,
                scale,
                Some(project_dir),
                &mut AnnotationAssetCache::with_limit(annotation_cache_budget),
                (view.x as f64, view.y as f64),
                &mut || false,
                is_cancelled,
            )?;
        }
    }
    let border_width = effective_border_width(options, doc.export_settings.include_borders);
    if border_width > 0 {
        if !is_sub_view {
            apply_border(
                &mut preview,
                0,
                preview_width,
                preview_height,
                border_width,
                options.border_color,
            );
        } else {
            apply_sub_view_border(
                &mut preview,
                view,
                full_view,
                border_width,
                options.border_color,
            );
        }
    }

    Ok(preview)
}

fn apply_sub_view_border(
    preview: &mut RgbaImage,
    view: ViewRect,
    full_view: ViewRect,
    border_width: u32,
    color: [u8; 4],
) {
    let width = preview.width();
    let height = preview.height();
    let border = border_width.min(width.div_ceil(2)).min(height.div_ceil(2));
    if border == 0 {
        return;
    }
    let paint_left = view.x == full_view.x;
    let paint_top = view.y == full_view.y;
    let paint_right = view.x.saturating_add(i64::from(view.width))
        == full_view.x.saturating_add(i64::from(full_view.width));
    let paint_bottom = view.y.saturating_add(i64::from(view.height))
        == full_view.y.saturating_add(i64::from(full_view.height));
    let color = Rgba(color);
    for y in 0..height {
        let on_top = paint_top && y < border;
        let on_bottom = paint_bottom && y >= height.saturating_sub(border);
        for x in 0..width {
            let on_left = paint_left && x < border;
            let on_right = paint_right && x >= width.saturating_sub(border);
            if on_top || on_bottom || on_left || on_right {
                preview.put_pixel(x, y, color);
            }
        }
    }
}

#[expect(
    clippy::too_many_arguments,
    reason = "scaled compositing keeps geometry, source, and render policy explicit"
)]
fn composite_scaled_source(
    destination: &mut RgbaImage,
    source_image: &RgbaImage,
    source: &SourceAsset,
    placement: &PlacedSource,
    doc: &ProjectDocument,
    _layout: &CanvasLayout,
    view: ViewRect,
    scale: f64,
    options: &CompositeOptions,
    floating_policy: &FloatingMaskPolicy,
) {
    let destination_origin_x = ((placement.x - view.x) as f64 * scale).round() as i64;
    let destination_origin_y = ((placement.y - view.y) as f64 * scale).round() as i64;
    let visibility = PlacementVisibility::new(
        source.width,
        placement,
        &doc.stitches,
        options,
        floating_policy,
    );

    for scaled_y in 0..source_image.height() {
        let destination_y = destination_origin_y + i64::from(scaled_y);
        if destination_y < 0 || destination_y >= i64::from(destination.height()) {
            continue;
        }
        let source_y = ((u64::from(scaled_y) * u64::from(source.height))
            / u64::from(source_image.height())) as u32;
        let document_y = placement.y + i64::from(source_y);
        for scaled_x in 0..source_image.width() {
            let destination_x = destination_origin_x + i64::from(scaled_x);
            if destination_x < 0 || destination_x >= i64::from(destination.width()) {
                continue;
            }
            let source_x = ((u64::from(scaled_x) * u64::from(source.width))
                / u64::from(source_image.width())) as u32;
            if !visibility.allows(source_x, source_y, document_y) {
                continue;
            }
            blend_pixel(
                destination.get_pixel_mut(destination_x as u32, destination_y as u32),
                *source_image.get_pixel(scaled_x, scaled_y),
            );
        }
    }
}

fn decode_preview_source(
    source: &SourceAsset,
    path: &Path,
    scaled_width: u32,
    scaled_height: u32,
    persistent_preview_bytes: usize,
    memory_budget_bytes: usize,
    is_cancelled: &mut dyn FnMut() -> bool,
) -> Result<RgbaImage, RenderError> {
    if is_cancelled() {
        return Err(RenderError::Cancelled);
    }
    let source_bytes = rgba_bytes(source.width, source.height)?;
    let scaled_bytes = rgba_bytes(scaled_width, scaled_height)?;
    let decoded_peak = source_bytes
        .checked_mul(2)
        .and_then(|value| value.checked_add(scaled_bytes))
        .and_then(|value| value.checked_add(persistent_preview_bytes))
        .ok_or_else(|| RenderError::invalid("preview memory estimate overflows this platform"))?;

    if decoded_peak <= memory_budget_bytes {
        let decoded = stitch_formats::decode_image(path).map_err(|error| {
            RenderError::SourceDecodeFailed {
                path: path.display().to_string(),
                detail: error.to_string(),
            }
        })?;
        validate_source_dimensions(source, path, decoded.width(), decoded.height())?;
        return Ok(decoded
            .resize_exact(scaled_width, scaled_height, FilterType::Lanczos3)
            .into_rgba8());
    }

    if !has_png_signature(path)? {
        return Err(RenderError::MemoryBudgetExceeded(format!(
            "preview source {} exceeds the bounded decoder budget; use PNG input or a smaller source",
            path.display()
        )));
    }
    let streaming_peak = persistent_preview_bytes
        .checked_add(scaled_bytes)
        .and_then(|value| {
            rgba_bytes(source.width, 1)
                .ok()
                .and_then(|row| value.checked_add(row.saturating_mul(4)))
        })
        .ok_or_else(|| {
            RenderError::invalid("streaming preview memory estimate overflows this platform")
        })?;
    if streaming_peak > memory_budget_bytes {
        return Err(RenderError::MemoryBudgetExceeded(format!(
            "preview source {} cannot be downsampled within the bounded preview budget",
            path.display()
        )));
    }
    decode_png_preview_streaming(
        source,
        path,
        scaled_width,
        scaled_height,
        memory_budget_bytes,
        is_cancelled,
    )
}

fn decode_png_preview_streaming(
    source: &SourceAsset,
    path: &Path,
    scaled_width: u32,
    scaled_height: u32,
    memory_budget_bytes: usize,
    is_cancelled: &mut dyn FnMut() -> bool,
) -> Result<RgbaImage, RenderError> {
    let file = File::open(path)
        .map_err(|error| RenderError::io(path, format!("open PNG preview source: {error}")))?;
    let color_source = stitch_formats::color_source_for_path(path)
        .map_err(|error| RenderError::invalid(format!("read color metadata: {error}")))?
        .unwrap_or(stitch_formats::ColorSource::Srgb);
    let hdr = matches!(color_source, stitch_formats::ColorSource::Hdr(_));
    let decoder = configure_streaming_png_decoder(BufReader::new(file), hdr, memory_budget_bytes);
    let mut reader = decoder
        .read_info()
        .map_err(|error| RenderError::io(path, format!("decode PNG preview header: {error}")))?;
    validate_streaming_png_dimensions(path, reader.info().width, reader.info().height)?;
    validate_source_dimensions(source, path, reader.info().width, reader.info().height)?;
    if reader.info().interlaced {
        return Err(RenderError::Invalid(format!(
            "interlaced PNG preview source {} exceeds the bounded decoder budget",
            path.display()
        )));
    }
    let (color_type, bit_depth) = reader.output_color_type();
    let sixteen_bit = bit_depth == png::BitDepth::Sixteen;
    if !sixteen_bit && bit_depth != png::BitDepth::Eight {
        return Err(RenderError::Invalid(format!(
            "PNG preview source {} is not 8/16-bit color",
            path.display()
        )));
    }
    if hdr && !sixteen_bit {
        return Err(RenderError::Invalid(format!(
            "PNG preview source {} declares an HDR transfer but is not 16-bit",
            path.display()
        )));
    }
    let normalizer = color_source.build();

    let mut output = RgbaImage::new(scaled_width, scaled_height);
    let mut row_rgba = Vec::<u8>::with_capacity(source.width as usize * 4);
    let mut row16 = Vec::<u16>::with_capacity(if hdr { source.width as usize * 4 } else { 0 });
    let mut next_destination_y = 0u32;
    for source_y in 0..source.height {
        if source_y.is_multiple_of(PREVIEW_CANCEL_CHECK_ROWS) && is_cancelled() {
            return Err(RenderError::Cancelled);
        }
        let row = reader
            .next_row()
            .map_err(|error| RenderError::io(path, format!("decode PNG preview row: {error}")))?
            .ok_or_else(|| {
                RenderError::Invalid(format!("PNG preview source {} ended early", path.display()))
            })?;
        let needed = next_destination_y < scaled_height
            && ((u64::from(next_destination_y) * u64::from(source.height))
                / u64::from(scaled_height)) as u32
                == source_y;
        if !needed {
            continue;
        }
        if hdr {
            tone_mapped_row16_into(
                row.data(),
                color_type,
                0,
                source.width,
                &normalizer,
                &mut row16,
                &mut row_rgba,
            )?;
        } else {
            normalize_png_row_rgba(
                row.data(),
                color_type,
                0,
                source.width,
                &normalizer,
                &mut row_rgba,
            )?;
        }
        while next_destination_y < scaled_height
            && ((u64::from(next_destination_y) * u64::from(source.height))
                / u64::from(scaled_height)) as u32
                == source_y
        {
            for destination_x in 0..scaled_width {
                let source_x = ((u64::from(destination_x) * u64::from(source.width))
                    / u64::from(scaled_width)) as usize;
                let offset = source_x * 4;
                output.put_pixel(
                    destination_x,
                    next_destination_y,
                    Rgba([
                        row_rgba[offset],
                        row_rgba[offset + 1],
                        row_rgba[offset + 2],
                        row_rgba[offset + 3],
                    ]),
                );
            }
            next_destination_y += 1;
        }
    }
    if next_destination_y != scaled_height {
        return Err(RenderError::Invalid(format!(
            "PNG preview source {} did not produce every scaled row",
            path.display()
        )));
    }
    Ok(output)
}

pub(crate) fn scaled_dimension(dimension: u32, scale: f64) -> u32 {
    (f64::from(dimension) * scale).round().max(1.0) as u32
}

pub fn render_seam_preview(
    project_dir: &Path,
    seam_id: Uuid,
    viewport: (u32, u32, u32, u32),
) -> Result<PathBuf, RenderError> {
    render_seam_preview_crop(project_dir, seam_id, Some(viewport)).map(|result| result.path)
}

/// Rust-owned result for a selected-join crop. Geometry is above-source-local
/// and intentionally remains independent of the full document canvas.
#[derive(Debug, Clone)]
pub struct SeamPreviewRender {
    pub path: PathBuf,
    pub cache_identity: String,
    pub width: u32,
    pub height: u32,
    pub viewport: (u32, u32, u32, u32),
    pub overlap: (u32, u32, u32, u32),
    pub seam_path: Vec<(f64, f64)>,
    pub floating_masks: Vec<MaskRegion>,
}

/// Renders only the selected source pair at full source resolution (bounded
/// to the seam-preview dimension), including disabled and rejected joins.
/// `viewport` is above-source-local; `None` derives a bounded crop from the
/// pair's actual geometric overlap.
pub fn render_seam_preview_crop(
    project_dir: &Path,
    seam_id: Uuid,
    viewport: Option<(u32, u32, u32, u32)>,
) -> Result<SeamPreviewRender, RenderError> {
    let doc = project::load_project(project_dir)
        .map_err(|error| RenderError::invalid(format!("{error:?}")))?;
    let stitch = doc
        .stitches
        .iter()
        .find(|stitch| stitch.id == seam_id)
        .ok_or_else(|| RenderError::invalid("seam not found"))?;
    let above_source = doc
        .sources
        .iter()
        .find(|source| source.id == stitch.above_source_id)
        .ok_or_else(|| RenderError::invalid("above source not found"))?;
    let below_source = doc
        .sources
        .iter()
        .find(|source| source.id == stitch.below_source_id)
        .ok_or_else(|| RenderError::invalid("below source not found"))?;
    let above_path = project_dir.join(&above_source.local_path);
    let below_path = project_dir.join(&below_source.local_path);

    let offset_x = stitch
        .alignment
        .offset_x
        .saturating_add(stitch.manual_offset_adjustment.0);
    let offset_y = stitch
        .alignment
        .offset_y
        .saturating_add(stitch.manual_offset_adjustment.1);
    let real_overlap = above_source_overlap(
        above_source.width,
        above_source.height,
        below_source.width,
        below_source.height,
        offset_x,
        offset_y,
    )
    .map(|bounds| (bounds.x, bounds.y, bounds.width, bounds.height));
    let preview_bounds = real_overlap.unwrap_or_else(|| {
        (
            0,
            0,
            above_source.width.min(below_source.width),
            above_source.height.min(below_source.height),
        )
    });
    if preview_bounds.2 == 0 || preview_bounds.3 == 0 {
        return Err(RenderError::invalid(
            "selected pair has no pixels to preview",
        ));
    }
    let view = viewport.unwrap_or(preview_bounds);
    if view.2 == 0 || view.3 == 0 {
        return Err(RenderError::invalid(
            "seam viewport must have non-zero dimensions",
        ));
    }
    if viewport.is_some() && (view.2 > PREVIEW_MAX_DIMENSION || view.3 > PREVIEW_MAX_DIMENSION) {
        return Err(RenderError::invalid(
            "seam viewport exceeds the supported 4096 pixel bounds",
        ));
    }
    if view.0.checked_add(view.2).is_none() || view.1.checked_add(view.3).is_none() {
        return Err(RenderError::Overflow(
            "seam viewport bounds overflow".into(),
        ));
    }
    if view.0 >= above_source.width || view.1 >= above_source.height {
        return Err(RenderError::invalid(
            "above source viewport starts outside the image",
        ));
    }

    let preview_scale = (f64::from(PREVIEW_MAX_DIMENSION) / f64::from(view.2.max(view.3))).min(1.0);
    let preview_width = scaled_dimension(view.2, preview_scale);
    let preview_height = scaled_dimension(view.3, preview_scale);

    // Decode only the visible region (downsampling on the fly when an automatic
    // overlap exceeds 4096 px so the entire overlap remains visible instead of
    // truncating right/bottom regions).
    let above_region_w = view.2.min(above_source.width.saturating_sub(view.0));
    let above_region_h = view.3.min(above_source.height.saturating_sub(view.1));
    let above_target_w = scaled_dimension(above_region_w, preview_scale);
    let above_target_h = scaled_dimension(above_region_h, preview_scale);
    let above = decode_region_bounded(
        above_source,
        &above_path,
        view.0,
        view.1,
        above_region_w,
        above_region_h,
        above_target_w,
        above_target_h,
    )?;

    let below_left = (i64::from(view.0) - i64::from(offset_x))
        .clamp(0, i64::from(below_source.width.saturating_sub(1)));
    let below_top = (i64::from(view.1) - i64::from(offset_y))
        .clamp(0, i64::from(below_source.height.saturating_sub(1)));
    let below_limit_x = i64::from(view.0.saturating_add(view.2)) - i64::from(offset_x);
    let below_limit_y = i64::from(view.1.saturating_add(view.3)) - i64::from(offset_y);
    let below_right = below_limit_x.clamp(0, i64::from(below_source.width));
    let below_bottom = below_limit_y.clamp(0, i64::from(below_source.height));
    let below_w = below_right.saturating_sub(below_left) as u32;
    let below_h = below_bottom.saturating_sub(below_top) as u32;
    let below = if below_w == 0 || below_h == 0 {
        RgbaImage::new(0, 0)
    } else {
        let below_target_w = scaled_dimension(below_w, preview_scale);
        let below_target_h = scaled_dimension(below_h, preview_scale);
        decode_region_bounded(
            below_source,
            &below_path,
            below_left as u32,
            below_top as u32,
            below_w,
            below_h,
            below_target_w,
            below_target_h,
        )?
    };

    let mut preview = RgbaImage::from_pixel(preview_width, preview_height, Rgba([0, 0, 0, 0]));
    let seam_midpoint = real_overlap.map_or_else(
        || f64::from(view.1) + f64::from(view.3) / 2.0,
        |overlap| f64::from(overlap.1) + f64::from(overlap.3) / 2.0,
    );
    let source_coordinate = |index: u32, output_extent: u32, source_extent: u32| {
        if output_extent <= 1 || source_extent <= 1 {
            0
        } else {
            ((u64::from(index) * u64::from(source_extent - 1)) / u64::from(output_extent - 1))
                as u32
        }
    };
    // Precompute seam y per output column once in O(preview_width + P) for
    // monotonic seam paths so compositing stays O(W*H).
    let seam_y_by_col: Vec<f64> = if stitch.seam_path.is_empty() {
        vec![seam_midpoint; preview_width as usize]
    } else if stitch.seam_path.len() == 1 {
        vec![stitch.seam_path[0].1; preview_width as usize]
    } else if stitch
        .seam_path
        .windows(2)
        .all(|pair| pair[0].0 <= pair[1].0)
    {
        let mut segment = 0usize;
        let last_segment = stitch.seam_path.len() - 2;
        let first = stitch.seam_path[0];
        let last = stitch.seam_path[stitch.seam_path.len() - 1];
        (0..preview_width)
            .map(|x| {
                let above_x = f64::from(view.0 + source_coordinate(x, preview_width, view.2));
                while segment < last_segment && above_x > stitch.seam_path[segment + 1].0 {
                    segment += 1;
                }
                if above_x < first.0 {
                    first.1
                } else if above_x > last.0 {
                    last.1
                } else {
                    let (x0, y0) = stitch.seam_path[segment];
                    let (x1, y1) = stitch.seam_path[segment + 1];
                    if (x1 - x0).abs() <= f64::EPSILON {
                        (y0 + y1) * 0.5
                    } else {
                        y0 + (y1 - y0) * ((above_x - x0) / (x1 - x0))
                    }
                }
            })
            .collect()
    } else {
        (0..preview_width)
            .map(|x| {
                let above_x = view.0 + source_coordinate(x, preview_width, view.2);
                seam_y_at(&stitch.seam_path, f64::from(above_x)).unwrap_or(seam_midpoint)
            })
            .collect()
    };
    let remove_floating_masks =
        doc.floating_control_mode != FloatingControlMode::PreserveEverything;
    let floating_policy = FloatingMaskPolicy::for_document(&doc);
    let above_offset_x = view.0;
    let above_offset_y = view.1;
    for y in 0..preview_height {
        let above_y = view.1 + source_coordinate(y, preview_height, view.3);
        let cropped_above_y = above_y - above_offset_y;
        let mapped_above_y = (above_region_h > 0 && cropped_above_y < above_region_h).then(|| {
            ((u64::from(cropped_above_y) * u64::from(above.height())) / u64::from(above_region_h))
                as u32
        });
        let below_y = i64::from(above_y) - i64::from(offset_y);
        let cropped_below_y = below_y - below_top;
        let mapped_below_y = (below_h > 0
            && cropped_below_y >= 0
            && cropped_below_y < i64::from(below_h))
        .then(|| {
            ((cropped_below_y as u64 * u64::from(below.height())) / u64::from(below_h)) as u32
        });
        for x in 0..preview_width {
            let above_x = view.0 + source_coordinate(x, preview_width, view.2);
            let cropped_above_x = above_x - above_offset_x;
            let above_pixel = mapped_above_y.and_then(|ay| {
                (above_region_w > 0 && cropped_above_x < above_region_w).then(|| {
                    let ax = ((u64::from(cropped_above_x) * u64::from(above.width()))
                        / u64::from(above_region_w)) as u32;
                    *above.get_pixel(ax, ay)
                })
            });
            let below_x = i64::from(above_x) - i64::from(offset_x);
            let cropped_below_x = below_x - below_left;
            let below_pixel = mapped_below_y.and_then(|by| {
                (below_w > 0 && cropped_below_x >= 0 && cropped_below_x < i64::from(below_w)).then(
                    || {
                        let bx = ((cropped_below_x as u64 * u64::from(below.width()))
                            / u64::from(below_w)) as u32;
                        *below.get_pixel(bx, by)
                    },
                )
            });
            let above_allowed = above_pixel.is_some_and(|_| {
                !remove_floating_masks
                    || stitch.floating_masks.is_empty()
                    || !stitch
                        .floating_masks
                        .iter()
                        .enumerate()
                        .any(|(mask_index, mask)| {
                            above_x >= mask.x
                                && above_y >= mask.y
                                && above_x < mask.x.saturating_add(mask.width)
                                && above_y < mask.y.saturating_add(mask.height)
                                && floating_policy.removes_mask(stitch.id, mask_index, mask)
                        })
            });
            let seam_y = seam_y_by_col[x as usize];
            let choose_below =
                below_pixel.is_some() && (!above_allowed || f64::from(above_y) >= seam_y);
            let mut pixel = if above_allowed {
                above_pixel.unwrap_or(Rgba([0, 0, 0, 0]))
            } else {
                Rgba([0, 0, 0, 0])
            };
            if choose_below {
                if let Some(below_sample) = below_pixel {
                    blend_pixel(&mut pixel, below_sample);
                }
            }
            preview.put_pixel(x, y, pixel);
        }
    }

    let revision = Uuid::new_v4().to_string();
    let file_name = format!("seam_{seam_id}_{revision}.png");
    let preview_path = project_dir.join("previews").join(&file_name);
    atomic_save_png(&preview, &preview_path)?;
    cleanup_seam_previews(project_dir, seam_id, &file_name);
    Ok(SeamPreviewRender {
        path: preview_path,
        cache_identity: format!("{seam_id}:{revision}"),
        width: preview_width,
        height: preview_height,
        viewport: view,
        // A zero-sized overlap explicitly tells clients that the useful
        // fallback pair image is read-only until a nudge creates real shared
        // geometry.
        overlap: real_overlap.unwrap_or((0, 0, 0, 0)),
        seam_path: stitch.seam_path.clone(),
        floating_masks: stitch.floating_masks.clone(),
    })
}

#[expect(
    clippy::too_many_arguments,
    reason = "bounded region decode keeps source geometry, region bounds, and target preview dimensions explicit"
)]
fn decode_region_bounded(
    source: &SourceAsset,
    path: &Path,
    region_x: u32,
    region_y: u32,
    region_w: u32,
    region_h: u32,
    target_w: u32,
    target_h: u32,
) -> Result<RgbaImage, RenderError> {
    if region_w == 0 || region_h == 0 {
        return Ok(RgbaImage::new(0, 0));
    }
    if region_w <= PREVIEW_MAX_DIMENSION && region_h <= PREVIEW_MAX_DIMENSION {
        return stitch_formats::decode_image_region(path, region_x, region_y, region_w, region_h)
            .map_err(|error| RenderError::invalid(format!("region decode source: {error}")));
    }
    if has_png_signature(path)? {
        return decode_png_region_downsampled(
            source, path, region_x, region_y, region_w, region_h, target_w, target_h,
        );
    }
    let decoded =
        stitch_formats::decode_image(path).map_err(|error| RenderError::SourceDecodeFailed {
            path: path.display().to_string(),
            detail: error.to_string(),
        })?;
    validate_source_dimensions(source, path, decoded.width(), decoded.height())?;
    let rgba = decoded.into_rgba8();
    let cropped =
        image::imageops::crop_imm(&rgba, region_x, region_y, region_w, region_h).to_image();
    Ok(image::imageops::resize(
        &cropped,
        target_w,
        target_h,
        FilterType::Lanczos3,
    ))
}

#[expect(
    clippy::too_many_arguments,
    reason = "streaming downsampled PNG region decode keeps source geometry, crop window, and target size explicit"
)]
fn decode_png_region_downsampled(
    source: &SourceAsset,
    path: &Path,
    region_x: u32,
    region_y: u32,
    region_w: u32,
    region_h: u32,
    target_w: u32,
    target_h: u32,
) -> Result<RgbaImage, RenderError> {
    let file = File::open(path)
        .map_err(|error| RenderError::io(path, format!("open PNG seam preview source: {error}")))?;
    let color_source = stitch_formats::color_source_for_path(path)
        .map_err(|error| RenderError::invalid(format!("read color metadata: {error}")))?
        .unwrap_or(stitch_formats::ColorSource::Srgb);
    let hdr = matches!(color_source, stitch_formats::ColorSource::Hdr(_));
    let decoder = configure_streaming_png_decoder(BufReader::new(file), hdr, PREVIEW_MEMORY_BUDGET);
    let mut reader = decoder
        .read_info()
        .map_err(|error| RenderError::io(path, format!("decode PNG preview header: {error}")))?;
    validate_streaming_png_dimensions(path, reader.info().width, reader.info().height)?;
    validate_source_dimensions(source, path, reader.info().width, reader.info().height)?;
    if reader.info().interlaced {
        return Err(RenderError::Invalid(format!(
            "interlaced PNG preview source {} exceeds the bounded decoder budget",
            path.display()
        )));
    }
    let (color_type, bit_depth) = reader.output_color_type();
    let sixteen_bit = bit_depth == png::BitDepth::Sixteen;
    if !sixteen_bit && bit_depth != png::BitDepth::Eight {
        return Err(RenderError::Invalid(format!(
            "PNG preview source {} is not 8/16-bit color",
            path.display()
        )));
    }
    if hdr && !sixteen_bit {
        return Err(RenderError::Invalid(format!(
            "PNG preview source {} declares an HDR transfer but is not 16-bit",
            path.display()
        )));
    }
    let normalizer = color_source.build();

    let region_x_end = region_x.saturating_add(region_w).min(source.width);
    let region_y_end = region_y.saturating_add(region_h).min(source.height);
    let span = region_x_end.saturating_sub(region_x) as usize;
    let mut row_rgba = Vec::<u8>::with_capacity(span.saturating_mul(4));
    let mut row16 = Vec::<u16>::with_capacity(if hdr { span.saturating_mul(4) } else { 0 });
    let mut output = RgbaImage::new(target_w, target_h);
    let mut next_dest_y = 0u32;

    for source_y in 0..region_y_end {
        let row = reader
            .next_row()
            .map_err(|error| RenderError::io(path, format!("decode PNG preview row: {error}")))?
            .ok_or_else(|| {
                RenderError::Invalid(format!("PNG preview source {} ended early", path.display()))
            })?;
        if source_y < region_y || span == 0 {
            continue;
        }
        let local_y = source_y - region_y;
        let needed = next_dest_y < target_h
            && ((u64::from(next_dest_y) * u64::from(region_h)) / u64::from(target_h)) as u32
                == local_y;
        if !needed {
            continue;
        }
        if hdr {
            tone_mapped_row16_into(
                row.data(),
                color_type,
                region_x,
                region_x_end,
                &normalizer,
                &mut row16,
                &mut row_rgba,
            )?;
        } else {
            normalize_png_row_rgba(
                row.data(),
                color_type,
                region_x,
                region_x_end,
                &normalizer,
                &mut row_rgba,
            )?;
        }
        while next_dest_y < target_h
            && ((u64::from(next_dest_y) * u64::from(region_h)) / u64::from(target_h)) as u32
                == local_y
        {
            for dest_x in 0..target_w {
                let local_x =
                    ((u64::from(dest_x) * u64::from(region_w)) / u64::from(target_w)) as usize;
                let offset = local_x.min(span - 1) * 4;
                output.put_pixel(
                    dest_x,
                    next_dest_y,
                    Rgba([
                        row_rgba[offset],
                        row_rgba[offset + 1],
                        row_rgba[offset + 2],
                        row_rgba[offset + 3],
                    ]),
                );
            }
            next_dest_y += 1;
        }
    }
    Ok(output)
}

fn cleanup_seam_previews(project_dir: &Path, seam_id: Uuid, current_name: &str) {
    cleanup_revisioned_previews(project_dir, &format!("seam_{seam_id}_"), current_name, 8);
}

pub(crate) fn cleanup_revisioned_previews(
    project_dir: &Path,
    prefix: &str,
    current_name: &str,
    maximum: usize,
) {
    let directory = project_dir.join("previews");
    let mut entries: Vec<(PathBuf, SystemTime)> = fs::read_dir(directory)
        .ok()
        .into_iter()
        .flatten()
        .flatten()
        .filter_map(|entry| {
            let path = entry.path();
            let name = path.file_name()?.to_str()?;
            if !name.starts_with(prefix) || !name.ends_with(".png") {
                return None;
            }
            let modified = entry.metadata().ok()?.modified().ok()?;
            Some((path, modified))
        })
        .collect();
    entries.sort_by_key(|(_, modified)| *modified);
    while entries.len() > maximum {
        let (path, _) = entries.remove(0);
        if path.file_name().and_then(|name| name.to_str()) == Some(current_name) {
            continue;
        }
        let _ = fs::remove_file(path);
    }
}
