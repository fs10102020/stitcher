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
    render_annotations_with_assets_at, validate_annotations_for_render, AnnotationAssetCache,
};
use crate::compositing::CompositeOptions;
use crate::error::RenderError;
use crate::tiled_canvas::{
    annotation_intersects_view, apply_border, apply_scaled_reconstruction_regions, atomic_save_png,
    blend_pixel, build_layout, build_reconstruction_regions_for_view, document_view,
    effective_border_width, has_png_signature, png_row_pixel, project_sources,
    rectangles_intersect, rgba_bytes, seam_y_at, shifted_annotations, source_pixel_is_visible,
    validate_render_request, validate_source_dimensions, CanvasLayout, PlacedSource, ViewRect,
};

const PREVIEW_MAX_DIMENSION: u32 = 4096;
const PREVIEW_MEMORY_BUDGET: usize = 256 * 1024 * 1024;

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

    let mut never_cancelled = || false;
    let reconstruction = build_reconstruction_regions_for_view(
        &sources,
        doc,
        layout,
        options,
        is_sub_view.then_some(view),
        &mut never_cancelled,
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
            render_annotations_with_assets_at(
                &mut preview,
                &shifted,
                scale,
                Some(project_dir),
                &mut AnnotationAssetCache::with_limit(annotation_cache_budget),
                (view.x as f64, view.y as f64),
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

    for scaled_y in 0..source_image.height() {
        let destination_y = destination_origin_y + i64::from(scaled_y);
        if destination_y < 0 || destination_y >= i64::from(destination.height()) {
            continue;
        }
        let source_y = ((u64::from(scaled_y) * u64::from(source.height))
            / u64::from(source_image.height())) as u32;
        for scaled_x in 0..source_image.width() {
            let destination_x = destination_origin_x + i64::from(scaled_x);
            if destination_x < 0 || destination_x >= i64::from(destination.width()) {
                continue;
            }
            let source_x = ((u64::from(scaled_x) * u64::from(source.width))
                / u64::from(source_image.width())) as u32;
            let document_x = placement.x + i64::from(source_x);
            let document_y = placement.y + i64::from(source_y);
            if !source_pixel_is_visible(
                source_x,
                source_y,
                document_x,
                document_y,
                placement,
                &doc.stitches,
                options,
                floating_policy,
            ) {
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
) -> Result<RgbaImage, RenderError> {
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
    decode_png_preview_streaming(source, path, scaled_width, scaled_height)
}

fn decode_png_preview_streaming(
    source: &SourceAsset,
    path: &Path,
    scaled_width: u32,
    scaled_height: u32,
) -> Result<RgbaImage, RenderError> {
    let file = File::open(path)
        .map_err(|error| RenderError::io(path, format!("open PNG preview source: {error}")))?;
    let mut decoder = png::Decoder::new(BufReader::new(file));
    let color_source = stitch_formats::color_source_for_path(path)
        .map_err(|error| RenderError::invalid(format!("read color metadata: {error}")))?
        .unwrap_or(stitch_formats::ColorSource::Srgb);
    let hdr = matches!(color_source, stitch_formats::ColorSource::Hdr(_));
    let mut transformations = png::Transformations::ALPHA | png::Transformations::EXPAND;
    if !hdr {
        transformations |= png::Transformations::STRIP_16;
    }
    decoder.set_transformations(transformations);
    let mut reader = decoder
        .read_info()
        .map_err(|error| RenderError::io(path, format!("decode PNG preview header: {error}")))?;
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
    let mut next_destination_y = 0u32;
    for source_y in 0..source.height {
        let row = reader
            .next_row()
            .map_err(|error| RenderError::io(path, format!("decode PNG preview row: {error}")))?
            .ok_or_else(|| {
                RenderError::Invalid(format!("PNG preview source {} ended early", path.display()))
            })?;
        let row_pixels: Vec<u8>;
        let (row_samples, row_color_type) = if hdr {
            row_pixels = crate::tiled_canvas::tone_mapped_row16(
                row.data(),
                color_type,
                source.width,
                &normalizer,
            )?;
            (row_pixels.as_slice(), png::ColorType::Rgba)
        } else {
            (row.data(), color_type)
        };
        while next_destination_y < scaled_height
            && ((u64::from(next_destination_y) * u64::from(source.height))
                / u64::from(scaled_height)) as u32
                == source_y
        {
            for destination_x in 0..scaled_width {
                let source_x = ((u64::from(destination_x) * u64::from(source.width))
                    / u64::from(scaled_width)) as usize;
                let mut pixel = png_row_pixel(row_samples, row_color_type, source_x)?;
                if !hdr {
                    normalizer.apply_rgba8(&mut pixel.0);
                }
                output.put_pixel(destination_x, next_destination_y, pixel);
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
    let view = match viewport {
        Some(viewport) => viewport,
        None => {
            // Clamp the derived crop to the preview dimension so decoding is
            // bounded even when the overlap is extremely long. The preview
            // output scale is applied afterward.
            let scale = (f64::from(PREVIEW_MAX_DIMENSION)
                / f64::from(preview_bounds.2.max(preview_bounds.3)))
            .min(1.0);
            (
                preview_bounds.0,
                preview_bounds.1,
                scaled_dimension(preview_bounds.2, scale),
                scaled_dimension(preview_bounds.3, scale),
            )
        }
    };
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

    // Decode only the viewport region to stay within the memory budget.
    let full_above =
        stitch_formats::decode_image_region(&above_path, view.0, view.1, view.2, view.3).map_err(
            |error| RenderError::invalid(format!("region decode above source: {error}")),
        )?;
    if view.0 > above_source.width || view.1 > above_source.height {
        return Err(RenderError::invalid(
            "above source viewport starts outside the image",
        ));
    }
    let above = &full_above;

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
    let full_below: RgbaImage;
    let below: &RgbaImage;
    if below_w == 0 || below_h == 0 {
        full_below = RgbaImage::new(view.2, view.3);
        below = &full_below;
    } else {
        full_below = stitch_formats::decode_image_region(
            &below_path,
            below_left as u32,
            below_top as u32,
            below_w,
            below_h,
        )
        .map_err(|error| RenderError::invalid(format!("region decode below source: {error}")))?;
        below = &full_below;
    }

    let preview_scale = (f64::from(PREVIEW_MAX_DIMENSION) / f64::from(view.2.max(view.3))).min(1.0);
    let preview_width = scaled_dimension(view.2, preview_scale);
    let preview_height = scaled_dimension(view.3, preview_scale);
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
    let remove_floating_masks =
        doc.floating_control_mode != FloatingControlMode::PreserveEverything;
    let floating_policy = FloatingMaskPolicy::for_document(&doc);
    let above_offset_x = view.0;
    let above_offset_y = view.1;
    for y in 0..preview_height {
        let above_y = view.1 + source_coordinate(y, preview_height, view.3);
        let cropped_above_y = above_y - above_offset_y;
        for x in 0..preview_width {
            let above_x = view.0 + source_coordinate(x, preview_width, view.2);
            let cropped_above_x = above_x - above_offset_x;
            let above_pixel = (cropped_above_x < above.width() && cropped_above_y < above.height())
                .then(|| *above.get_pixel(cropped_above_x, cropped_above_y));
            let below_x = i64::from(above_x) - i64::from(offset_x);
            let below_y = i64::from(above_y) - i64::from(offset_y);
            let cropped_below_x = below_x - below_left;
            let cropped_below_y = below_y - below_top;
            let below_pixel = (cropped_below_x >= 0
                && cropped_below_y >= 0
                && cropped_below_x < i64::from(below.width())
                && cropped_below_y < i64::from(below.height()))
            .then(|| *below.get_pixel(cropped_below_x as u32, cropped_below_y as u32));
            let above_allowed = above_pixel.is_some_and(|_| {
                !remove_floating_masks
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
            let seam_y = seam_y_at(&stitch.seam_path, f64::from(above_x)).unwrap_or(seam_midpoint);
            let choose_below =
                below_pixel.is_some() && (!above_allowed || f64::from(above_y) >= seam_y);
            if choose_below {
                if let Some(pixel) = below_pixel {
                    preview.put_pixel(x, y, pixel);
                    continue;
                }
            }
            if let Some(pixel) = above_pixel.filter(|_| above_allowed) {
                preview.put_pixel(x, y, pixel);
            } else if let Some(pixel) = below_pixel {
                preview.put_pixel(x, y, pixel);
            }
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

fn cleanup_seam_previews(project_dir: &Path, seam_id: Uuid, current_name: &str) {
    cleanup_revisioned_previews(project_dir, &format!("seam_{seam_id}_"), current_name, 8);
}

fn cleanup_revisioned_previews(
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
