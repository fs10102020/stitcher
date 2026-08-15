use std::cell::RefCell;
use std::collections::HashMap;
use std::path::{Path, PathBuf};
use std::rc::Rc;
use std::sync::OnceLock;

use ab_glyph::{point, Font, FontRef, Glyph, GlyphId, PxScale, ScaleFont};
use image::{Rgba, RgbaImage};
use stitch_core::{Annotation, AnnotationType};

use crate::error::RenderError;
use tiny_skia::{
    ColorU8, FilterQuality, Paint, Path as TinyPath, PathBuilder, Pixmap, PixmapPaint, Rect,
    Stroke, Transform,
};

const NOTO_SANS: &[u8] = include_bytes!("../../../assets/fonts/NotoSans-Regular.ttf");
const NOTO_SANS_CJK: &[u8] = include_bytes!("../../../assets/fonts/NotoSansCJK-Regular.ttc");
/// Proportional CJK faces in the collection: JP, KR, SC, TC, HK.
const NOTO_SANS_CJK_FACES: [usize; 5] = [0, 2, 3, 1, 4];

#[derive(Debug, Default)]
pub struct AnnotationAssetCache {
    images: HashMap<PathBuf, (RgbaImage, usize, u64)>,
    bytes: usize,
    clock: u64,
    budget: Option<SharedByteBudget>,
}

#[derive(Debug)]
pub(crate) struct ByteBudget {
    pub(crate) limit: Option<usize>,
    pub(crate) used: usize,
}

impl Default for ByteBudget {
    fn default() -> Self {
        Self {
            limit: Some(0),
            used: 0,
        }
    }
}

pub(crate) type SharedByteBudget = Rc<RefCell<ByteBudget>>;

pub(crate) fn shared_byte_budget(max_bytes: usize) -> SharedByteBudget {
    Rc::new(RefCell::new(ByteBudget {
        limit: Some(max_bytes),
        used: 0,
    }))
}

#[derive(Debug)]
pub(crate) struct ByteBudgetReservation {
    budget: SharedByteBudget,
    bytes: usize,
}

impl Drop for ByteBudgetReservation {
    fn drop(&mut self) {
        let mut budget = self.budget.borrow_mut();
        budget.used = budget.used.saturating_sub(self.bytes);
    }
}

pub(crate) fn reserve_shared_budget(
    budget: &SharedByteBudget,
    bytes: usize,
) -> Option<ByteBudgetReservation> {
    let mut state = budget.borrow_mut();
    if state
        .limit
        .is_some_and(|limit| state.used.saturating_add(bytes) > limit)
    {
        return None;
    }
    state.used = state.used.saturating_add(bytes);
    drop(state);
    Some(ByteBudgetReservation {
        budget: budget.clone(),
        bytes,
    })
}

impl AnnotationAssetCache {
    pub fn with_budget(max_bytes: usize) -> Self {
        if max_bytes == 0 {
            return Self::default();
        }
        Self::with_limit(max_bytes)
    }

    pub(crate) fn with_limit(max_bytes: usize) -> Self {
        Self {
            budget: Some(Rc::new(RefCell::new(ByteBudget {
                limit: Some(max_bytes),
                used: 0,
            }))),
            ..Self::default()
        }
    }

    pub(crate) fn with_shared_budget(budget: SharedByteBudget) -> Self {
        Self {
            budget: Some(budget),
            ..Self::default()
        }
    }

    pub(crate) fn reserve_scratch(
        &mut self,
        bytes: usize,
    ) -> Result<Option<ByteBudgetReservation>, RenderError> {
        let Some(budget) = self.budget.clone() else {
            return Ok(None);
        };
        while !self.budget_has_room(bytes) {
            let Some(oldest) = self
                .images
                .iter()
                .min_by_key(|(_, (_, _, last_used))| *last_used)
                .map(|(key, _)| key.clone())
            else {
                break;
            };
            let _ = self.remove(&oldest);
        }
        reserve_shared_budget(&budget, bytes)
            .map(Some)
            .ok_or_else(|| {
                RenderError::MemoryBudgetExceeded(format!(
                    "annotation scratch storage requires {bytes} bytes in the shared render budget"
                ))
            })
    }

    fn remove(&mut self, path: &Path) -> Option<(RgbaImage, usize, u64)> {
        let entry = self.images.remove(path)?;
        self.bytes = self.bytes.saturating_sub(entry.1);
        if let Some(budget) = &self.budget {
            let mut budget = budget.borrow_mut();
            budget.used = budget.used.saturating_sub(entry.1);
        }
        Some(entry)
    }

    fn budget_has_room(&self, additional: usize) -> bool {
        let Some(budget) = &self.budget else {
            return true;
        };
        let budget = budget.borrow();
        budget
            .limit
            .is_none_or(|limit| budget.used.saturating_add(additional) <= limit)
    }

    fn insert(&mut self, path: PathBuf, image: RgbaImage) -> Result<(), RgbaImage> {
        let bytes = usize::try_from(image.width())
            .ok()
            .and_then(|width| {
                usize::try_from(image.height())
                    .ok()
                    .and_then(|height| width.checked_mul(height))
            })
            .and_then(|pixels| pixels.checked_mul(4))
            .unwrap_or(usize::MAX);
        if self.images.contains_key(&path) {
            let _ = self.remove(&path);
        }
        // Evict local assets before asking the shared ledger for room. Source
        // assets use the same ledger, so this never creates a second budget.
        while !self.budget_has_room(bytes) {
            let Some(oldest) = self
                .images
                .iter()
                .min_by_key(|(_, (_, _, last_used))| *last_used)
                .map(|(key, _)| key.clone())
            else {
                break;
            };
            let _ = self.remove(&oldest);
        }
        if let Some(budget) = &self.budget {
            let mut budget = budget.borrow_mut();
            if budget
                .limit
                .is_some_and(|limit| budget.used.saturating_add(bytes) > limit)
            {
                return Err(image);
            }
            budget.used = budget.used.saturating_add(bytes);
        }
        self.clock = self.clock.wrapping_add(1);
        self.bytes = self.bytes.saturating_add(bytes);
        self.images.insert(path, (image, bytes, self.clock));
        Ok(())
    }

    fn get(&mut self, path: &Path) -> Option<&RgbaImage> {
        self.clock = self.clock.wrapping_add(1);
        let entry = self.images.get_mut(path)?;
        entry.2 = self.clock;
        Some(&entry.0)
    }
}

/// Renders vector and redaction annotations into an RGBA canvas.
///
/// Geometry is expressed in document pixels and multiplied by `scale`. Entries
/// are rendered in ascending z-order. Invalid or out-of-bounds geometry is
/// ignored instead of being moved to the canvas origin.
pub fn render_annotations(canvas: &mut RgbaImage, annotations: &[Annotation], scale: f64) {
    let mut cache = AnnotationAssetCache::default();
    let _ =
        render_annotations_with_assets_at(canvas, annotations, scale, None, &mut cache, (0.0, 0.0));
}

/// Renders all annotation types, resolving image assets relative to the
/// project root. Missing or escaping assets fail closed so an authoritative
/// export cannot silently omit user content.
pub fn render_annotations_with_assets(
    canvas: &mut RgbaImage,
    annotations: &[Annotation],
    scale: f64,
    asset_root: Option<&Path>,
    cache: &mut AnnotationAssetCache,
) -> Result<(), RenderError> {
    render_annotations_with_assets_at(canvas, annotations, scale, asset_root, cache, (0.0, 0.0))
}

/// Renders annotations whose geometry is local to a canvas with the supplied
/// document-space origin. The origin keeps pixelation blocks stable when the
/// canvas is a stripe instead of the full document.
pub(crate) fn render_annotations_with_assets_at(
    canvas: &mut RgbaImage,
    annotations: &[Annotation],
    scale: f64,
    asset_root: Option<&Path>,
    cache: &mut AnnotationAssetCache,
    document_origin: (f64, f64),
) -> Result<(), RenderError> {
    if canvas.width() == 0 || canvas.height() == 0 || !scale.is_finite() || scale <= 0.0 {
        return Ok(());
    }

    validate_annotations_for_render(annotations)?;

    let pixmap_bytes = usize::try_from(canvas.width())
        .ok()
        .and_then(|width| {
            usize::try_from(canvas.height())
                .ok()
                .and_then(|height| width.checked_mul(height))
        })
        .and_then(|pixels| pixels.checked_mul(4))
        .ok_or_else(|| {
            RenderError::invalid("annotation canvas memory estimate overflows this platform")
        })?;
    let _pixmap_reservation = cache.reserve_scratch(pixmap_bytes)?;
    let Some(mut pixmap) = Pixmap::new(canvas.width(), canvas.height()) else {
        return Err(RenderError::invalid(
            "annotation canvas dimensions are unsupported",
        ));
    };
    copy_image_to_pixmap(canvas, &mut pixmap);

    let mut visible: Vec<&Annotation> = annotations.iter().filter(|entry| entry.visible).collect();
    visible.sort_by_key(|entry| entry.z_order);

    for annotation in visible {
        let transform = annotation_transform(annotation, scale);
        match annotation.annotation_type {
            AnnotationType::Rectangle => {
                let Some(rect) = annotation_rect(annotation, scale) else {
                    continue;
                };
                let path = PathBuilder::from_rect(rect);
                fill_optional(&mut pixmap, &path, annotation, transform);
                stroke_path(&mut pixmap, &path, annotation, scale, transform);
            }
            AnnotationType::Ellipse => {
                let Some(rect) = annotation_rect(annotation, scale) else {
                    continue;
                };
                let Some(path) = PathBuilder::from_oval(rect) else {
                    continue;
                };
                fill_optional(&mut pixmap, &path, annotation, transform);
                stroke_path(&mut pixmap, &path, annotation, scale, transform);
            }
            AnnotationType::Line | AnnotationType::Arrow | AnnotationType::FreehandPath => {
                let Some(points) = scaled_points(annotation, scale) else {
                    continue;
                };
                let Some(path) = polyline(&points) else {
                    continue;
                };
                stroke_path(&mut pixmap, &path, annotation, scale, transform);
                if annotation.annotation_type == AnnotationType::Arrow {
                    draw_arrow_head(&mut pixmap, &points, annotation, scale, transform);
                }
            }
            AnnotationType::Highlight => {
                let Some(rect) = annotation_rect(annotation, scale) else {
                    continue;
                };
                let path = PathBuilder::from_rect(rect);
                let mut paint = annotation_paint(annotation, true);
                if annotation.style.fill_color.is_none() {
                    paint.set_color_rgba8(255, 235, 59, opacity(annotation, 0.35));
                }
                pixmap.fill_path(&path, &paint, tiny_skia::FillRule::Winding, transform, None);
            }
            AnnotationType::SolidRedaction
            | AnnotationType::BlurRegion
            | AnnotationType::PixelateRegion => {
                let Some(rect) = annotation_rect(annotation, scale) else {
                    continue;
                };
                match annotation.annotation_type {
                    AnnotationType::SolidRedaction => {
                        let path = PathBuilder::from_rect(rect);
                        let mut paint = Paint::default();
                        let color = annotation
                            .style
                            .fill_color
                            .as_deref()
                            .and_then(|value| parse_color(value).ok())
                            .unwrap_or([0, 0, 0, 255]);
                        // Redaction must never reveal the protected content: the fill
                        // is always fully opaque regardless of the shared opacity
                        // slider. Translucent rectangle fills cover that use case.
                        paint.set_color_rgba8(color[0], color[1], color[2], 255);
                        pixmap.fill_path(
                            &path,
                            &paint,
                            tiny_skia::FillRule::Winding,
                            transform,
                            None,
                        );
                    }
                    AnnotationType::BlurRegion => apply_box_blur(
                        &mut pixmap,
                        rect,
                        (annotation.style.blur_radius.max(0.0) * scale)
                            .round()
                            .max(1.0) as u32,
                        cache,
                    )?,
                    AnnotationType::PixelateRegion => {
                        apply_pixelate(
                            &mut pixmap,
                            rect,
                            (annotation.style.pixelate_block_size.max(0.0) * scale)
                                .round()
                                .max(1.0) as u32,
                            (document_origin.0 * scale) as f32,
                            (document_origin.1 * scale) as f32,
                        );
                    }
                    _ => unreachable!(),
                }
            }
            AnnotationType::GenerativeRemoval => {
                let Some(rect) = annotation_rect(annotation, scale) else {
                    continue;
                };
                apply_content_aware_fill(&mut pixmap, rect);
            }
            AnnotationType::Text => render_text(&mut pixmap, annotation, scale)?,
            AnnotationType::ImageOverlay => {
                render_image_overlay(&mut pixmap, annotation, scale, asset_root, cache, false)?;
            }
            AnnotationType::Watermark => {
                render_watermark(&mut pixmap, annotation, scale, asset_root, cache)?;
            }
        }
    }

    copy_pixmap_to_image(&pixmap, canvas);
    Ok(())
}

fn copy_image_to_pixmap(image: &RgbaImage, pixmap: &mut Pixmap) {
    for (destination, source) in pixmap.pixels_mut().iter_mut().zip(image.pixels()) {
        *destination = ColorU8::from_rgba(source[0], source[1], source[2], source[3]).premultiply();
    }
}

fn copy_pixmap_to_image(pixmap: &Pixmap, image: &mut RgbaImage) {
    for (destination, source) in image.pixels_mut().zip(pixmap.pixels()) {
        let color = source.demultiply();
        *destination = image::Rgba([color.red(), color.green(), color.blue(), color.alpha()]);
    }
}

/// One face in the fallback chain: the rasterizer (with its charmap for
/// coverage checks) and the shaper.
struct FaceEntry {
    font: FontRef<'static>,
    face: rustybuzz::Face<'static>,
}

impl FaceEntry {
    fn load(data: &'static [u8], index: usize, label: &str) -> Result<FaceEntry, RenderError> {
        let font = FontRef::try_from_slice_and_index(data, index as u32)
            .map_err(|error| RenderError::invalid(format!("load {label}: {error}")))?;
        let face = rustybuzz::Face::from_slice(data, index as u32)
            .ok_or_else(|| RenderError::invalid(format!("shape {label}")))?;
        Ok(FaceEntry { font, face })
    }

    /// Whether the face has a real glyph for the character.
    fn covers(&self, ch: char) -> bool {
        self.font.glyph_id(ch).0 != 0
    }
}

fn font_chain() -> Result<&'static [FaceEntry], RenderError> {
    static CHAIN: OnceLock<Result<Vec<FaceEntry>, RenderError>> = OnceLock::new();
    let chain = CHAIN.get_or_init(|| {
        let mut chain = Vec::with_capacity(6);
        chain.push(FaceEntry::load(NOTO_SANS, 0, "bundled Noto Sans font")?);
        for (position, index) in NOTO_SANS_CJK_FACES.iter().enumerate() {
            chain.push(FaceEntry::load(
                NOTO_SANS_CJK,
                *index,
                &format!("bundled Noto Sans CJK face {}", position + 1),
            )?);
        }
        Ok(chain)
    });
    match chain {
        Ok(chain) => Ok(chain),
        Err(error) => Err(error.clone()),
    }
}

fn render_text(
    pixmap: &mut Pixmap,
    annotation: &Annotation,
    scale: f64,
) -> Result<(), RenderError> {
    let Some(text) = annotation.text.as_deref().filter(|text| !text.is_empty()) else {
        return Ok(());
    };
    let Some(clip) = annotation_rect(annotation, scale) else {
        return Ok(());
    };
    draw_shaped_text(
        pixmap,
        annotation,
        scale,
        text,
        (clip.left(), clip.top()),
        clip,
    )
}

fn draw_shaped_text(
    pixmap: &mut Pixmap,
    annotation: &Annotation,
    scale: f64,
    text: &str,
    mut origin: (f32, f32),
    clip: Rect,
) -> Result<(), RenderError> {
    let chain = font_chain()?;
    let primary = &chain[0];
    let font_size = annotation
        .style
        .font_size
        .filter(|size| size.is_finite() && *size > 0.0)
        .unwrap_or(18.0)
        * scale;
    let font_size = font_size.clamp(1.0, 4096.0) as f32;
    let scaled_font = primary.font.as_scaled(PxScale::from(font_size));
    let ascent = scaled_font.ascent();
    let line_height = (scaled_font.height() * 1.2).max(font_size);
    let color = parse_color(&annotation.style.color).unwrap_or([0, 0, 0, 255]);
    let alpha = opacity(annotation, f64::from(color[3]) / 255.0);

    for (line_index, line) in text.lines().enumerate() {
        let baseline = origin.1 + ascent + line_index as f32 * line_height;
        if baseline - ascent >= clip.bottom() {
            break;
        }
        let characters: Vec<char> = line.chars().collect();
        let mut run_start = 0usize;
        while run_start < characters.len() {
            // Pick the first face in the chain that covers the run's first
            // character, then extend the run while it keeps covering.
            let Some(face_index) = chain
                .iter()
                .position(|face| face.covers(characters[run_start]))
            else {
                run_start += 1;
                continue;
            };
            let entry = &chain[face_index];
            let mut run_end = run_start + 1;
            while run_end < characters.len() && entry.covers(characters[run_end]) {
                run_end += 1;
            }
            draw_shaped_run(
                pixmap,
                entry,
                &characters[run_start..run_end],
                font_size,
                clip,
                annotation,
                scale,
                baseline,
                &mut origin.0,
                alpha,
                color,
            );
            run_start = run_end;
        }
    }
    Ok(())
}

#[expect(
    clippy::too_many_arguments,
    reason = "shaped runs carry font geometry, style, and paint state explicitly"
)]
fn draw_shaped_run(
    pixmap: &mut Pixmap,
    entry: &FaceEntry,
    run: &[char],
    font_size: f32,
    clip: Rect,
    annotation: &Annotation,
    scale: f64,
    baseline: f32,
    cursor_x: &mut f32,
    alpha: u8,
    color: [u8; 4],
) {
    let text: String = run.iter().collect();
    let mut buffer = rustybuzz::UnicodeBuffer::new();
    buffer.push_str(&text);
    buffer.guess_segment_properties();
    let glyphs = rustybuzz::shape(&entry.face, &[], buffer);
    let units_to_pixels = font_size / entry.face.units_per_em() as f32;
    let mut cursor_y = baseline;
    for (info, position) in glyphs.glyph_infos().iter().zip(glyphs.glyph_positions()) {
        let glyph_x = *cursor_x + position.x_offset as f32 * units_to_pixels;
        let glyph_y = cursor_y - position.y_offset as f32 * units_to_pixels;
        let glyph = Glyph {
            id: GlyphId(info.glyph_id as u16),
            scale: PxScale::from(font_size),
            position: point(glyph_x, glyph_y),
        };
        if let Some(outlined) = entry.font.outline_glyph(glyph) {
            let bounds = outlined.px_bounds();
            outlined.draw(|glyph_x, glyph_y, coverage| {
                let source_x = bounds.min.x.floor() as i32 + glyph_x as i32;
                let source_y = bounds.min.y.floor() as i32 + glyph_y as i32;
                if source_x < clip.left().floor() as i32
                    || source_y < clip.top().floor() as i32
                    || source_x >= clip.right().ceil() as i32
                    || source_y >= clip.bottom().ceil() as i32
                {
                    return;
                }
                let (target_x, target_y) =
                    rotate_annotation_pixel(annotation, scale, source_x, source_y);
                let coverage_alpha = (f32::from(alpha) * coverage).round() as u8;
                blend_pixmap_pixel(
                    pixmap,
                    target_x,
                    target_y,
                    Rgba([color[0], color[1], color[2], coverage_alpha]),
                );
            });
        }
        *cursor_x += position.x_advance as f32 * units_to_pixels;
        cursor_y -= position.y_advance as f32 * units_to_pixels;
        if *cursor_x >= clip.right() && position.x_advance >= 0 {
            break;
        }
    }
}

fn rotate_annotation_pixel(annotation: &Annotation, scale: f64, x: i32, y: i32) -> (i32, i32) {
    if !annotation.geometry.rotation.is_finite() || annotation.geometry.rotation == 0.0 {
        return (x, y);
    }
    let center_x = ((annotation.geometry.x + annotation.geometry.width / 2.0) * scale) as f32;
    let center_y = ((annotation.geometry.y + annotation.geometry.height / 2.0) * scale) as f32;
    let angle = (annotation.geometry.rotation as f32).to_radians();
    let dx = x as f32 - center_x;
    let dy = y as f32 - center_y;
    (
        (center_x + dx * angle.cos() - dy * angle.sin()).round() as i32,
        (center_y + dx * angle.sin() + dy * angle.cos()).round() as i32,
    )
}

fn blend_pixmap_pixel(pixmap: &mut Pixmap, x: i32, y: i32, source: Rgba<u8>) {
    if x < 0 || y < 0 || x >= pixmap.width() as i32 || y >= pixmap.height() as i32 {
        return;
    }
    let index = y as usize * pixmap.width() as usize + x as usize;
    let destination = pixmap.pixels()[index].demultiply();
    let source_alpha = u32::from(source[3]);
    let destination_alpha = u32::from(destination.alpha());
    let inverse_source = 255 - source_alpha;
    let output_alpha = source_alpha + (destination_alpha * inverse_source + 127) / 255;
    if output_alpha == 0 {
        return;
    }
    let out_alpha = f64::from(output_alpha) / 255.0;
    let source_alpha = f64::from(source_alpha) / 255.0;
    let destination_alpha = f64::from(destination_alpha) / 255.0;
    let destination_channels = [destination.red(), destination.green(), destination.blue()];
    let mut output = [0u8; 4];
    for channel in 0..3 {
        let source_linear = stitch_formats::srgb_to_linear(source[channel]);
        let destination_linear = stitch_formats::srgb_to_linear(destination_channels[channel]);
        let premultiplied = source_linear * source_alpha
            + destination_linear * destination_alpha * (1.0 - source_alpha);
        output[channel] = stitch_formats::linear_to_srgb(premultiplied / out_alpha);
    }
    output[3] = output_alpha as u8;
    pixmap.pixels_mut()[index] =
        ColorU8::from_rgba(output[0], output[1], output[2], output[3]).premultiply();
}

/// Fills a protected rectangle from its surrounding pixels without allocating
/// a second canvas or consulting a network/model service. This is deliberately
/// deterministic: the four boundary samples are linearly interpolated in
/// premultiplied RGBA space and averaged. It is a useful offline removal tool,
/// not a claim of semantic object understanding.
fn apply_content_aware_fill(pixmap: &mut Pixmap, rect: Rect) {
    let width = pixmap.width();
    let height = pixmap.height();
    if width == 0 || height == 0 {
        return;
    }
    let left = (rect.left().floor() as i64).clamp(0, i64::from(width)) as u32;
    let top = (rect.top().floor() as i64).clamp(0, i64::from(height)) as u32;
    let right = (rect.right().ceil() as i64).clamp(0, i64::from(width)) as u32;
    let bottom = (rect.bottom().ceil() as i64).clamp(0, i64::from(height)) as u32;
    if left >= right || top >= bottom {
        return;
    }

    let mix = |above: [u8; 4], below: [u8; 4], ratio: f32| {
        let ratio = ratio.clamp(0.0, 1.0);
        std::array::from_fn(|index| {
            (f32::from(above[index]) * (1.0 - ratio) + f32::from(below[index]) * ratio).round()
                as u8
        })
    };
    let average = |values: &[[u8; 4]]| {
        std::array::from_fn(|index| {
            (values
                .iter()
                .map(|value| u64::from(value[index]))
                .sum::<u64>()
                / values.len() as u64) as u8
        })
    };

    for y in top..bottom {
        for x in left..right {
            let horizontal = if left > 0 && right < width {
                let ratio = (x - left + 1) as f32 / (right - left + 1) as f32;
                Some(mix(
                    pixmap_rgba(pixmap, left - 1, y),
                    pixmap_rgba(pixmap, right, y),
                    ratio,
                ))
            } else {
                None
            };
            let vertical = if top > 0 && bottom < height {
                let ratio = (y - top + 1) as f32 / (bottom - top + 1) as f32;
                Some(mix(
                    pixmap_rgba(pixmap, x, top - 1),
                    pixmap_rgba(pixmap, x, bottom),
                    ratio,
                ))
            } else {
                None
            };
            let replacement = match (horizontal, vertical) {
                (Some(horizontal), Some(vertical)) => average(&[horizontal, vertical]),
                (Some(horizontal), None) => horizontal,
                (None, Some(vertical)) => vertical,
                (None, None) => pixmap_rgba(pixmap, left.saturating_sub(1), top.saturating_sub(1)),
            };
            pixmap.pixels_mut()[(y * width + x) as usize] = ColorU8::from_rgba(
                replacement[0],
                replacement[1],
                replacement[2],
                replacement[3],
            )
            .premultiply();
        }
    }
}

fn pixmap_rgba(pixmap: &Pixmap, x: u32, y: u32) -> [u8; 4] {
    let color = pixmap.pixels()[(y * pixmap.width() + x) as usize].demultiply();
    [color.red(), color.green(), color.blue(), color.alpha()]
}

fn render_image_overlay(
    pixmap: &mut Pixmap,
    annotation: &Annotation,
    scale: f64,
    asset_root: Option<&Path>,
    cache: &mut AnnotationAssetCache,
    watermark: bool,
) -> Result<(), RenderError> {
    let raw_path = annotation.text.as_deref().ok_or_else(|| {
        RenderError::invalid("image annotation is missing its project-relative asset path")
    })?;
    let raw_path = raw_path.strip_prefix("image:").unwrap_or(raw_path);
    let path = resolve_asset_path(asset_root, raw_path)?;
    let Some(rect) = annotation_rect(annotation, scale) else {
        return Ok(());
    };
    if let Some(image) = cache.get(&path) {
        return draw_image_overlay(pixmap, annotation, scale, rect, image, watermark);
    }
    let decoded = stitch_formats::decode_image(&path)
        .map_err(|error| RenderError::SourceDecodeFailed {
            path: path.display().to_string(),
            detail: error.to_string(),
        })?
        .into_rgba8();
    let image = match cache.insert(path.clone(), decoded) {
        Ok(()) => cache
            .get(&path)
            .ok_or_else(|| RenderError::invalid("inserted annotation asset must be retrievable"))?,
        Err(_) => {
            return Err(RenderError::MemoryBudgetExceeded(format!(
                "image annotation exceeds the shared render budget: {}",
                path.display()
            )))
        }
    };
    draw_image_overlay(pixmap, annotation, scale, rect, image, watermark)
}

fn draw_image_overlay(
    pixmap: &mut Pixmap,
    annotation: &Annotation,
    scale: f64,
    rect: Rect,
    image: &RgbaImage,
    watermark: bool,
) -> Result<(), RenderError> {
    let width = rect.width().round().max(1.0) as u32;
    let height = rect.height().round().max(1.0) as u32;
    let resized =
        image::imageops::resize(image, width, height, image::imageops::FilterType::Lanczos3);
    let Some(mut overlay) = Pixmap::new(width, height) else {
        return Err(RenderError::invalid(
            "image annotation dimensions are unsupported",
        ));
    };
    copy_image_to_pixmap(&resized, &mut overlay);
    let paint = PixmapPaint {
        opacity: if watermark {
            (annotation.style.opacity * 0.65).clamp(0.0, 1.0) as f32
        } else {
            annotation.style.opacity.clamp(0.0, 1.0) as f32
        },
        quality: FilterQuality::Bicubic,
        ..PixmapPaint::default()
    };
    pixmap.draw_pixmap(
        rect.left().round() as i32,
        rect.top().round() as i32,
        overlay.as_ref(),
        &paint,
        annotation_transform(annotation, scale),
        None,
    );
    Ok(())
}

fn render_watermark(
    pixmap: &mut Pixmap,
    annotation: &Annotation,
    scale: f64,
    asset_root: Option<&Path>,
    cache: &mut AnnotationAssetCache,
) -> Result<(), RenderError> {
    let Some(text) = annotation.text.as_deref().filter(|text| !text.is_empty()) else {
        return Ok(());
    };
    if text.starts_with("image:") {
        return render_image_overlay(pixmap, annotation, scale, asset_root, cache, true);
    }
    let Some(clip) = annotation_rect(annotation, scale) else {
        return Ok(());
    };
    let font_size = annotation.style.font_size.unwrap_or(24.0).max(1.0) * scale;
    let horizontal_step = (font_size * (text.chars().count().max(1) as f64 * 0.7 + 2.0)) as f32;
    let vertical_step = (font_size * 3.0) as f32;
    let mut row = 0usize;
    let mut y = clip.top();
    while y < clip.bottom() {
        let mut x = clip.left()
            - if row.is_multiple_of(2) {
                0.0
            } else {
                horizontal_step / 2.0
            };
        while x < clip.right() {
            draw_shaped_text(pixmap, annotation, scale, text, (x, y), clip)?;
            x += horizontal_step.max(1.0);
        }
        y += vertical_step.max(1.0);
        row += 1;
    }
    Ok(())
}

fn resolve_asset_path(asset_root: Option<&Path>, raw_path: &str) -> Result<PathBuf, RenderError> {
    let root = asset_root.ok_or_else(|| {
        RenderError::invalid(
            "image annotations require a project asset root during authoritative rendering",
        )
    })?;
    let relative = Path::new(raw_path);
    if relative.is_absolute() {
        return Err(RenderError::invalid(
            "image annotation asset paths must be project-relative",
        ));
    }
    let canonical_root = root
        .canonicalize()
        .map_err(|error| RenderError::io(root, format!("resolve project asset root: {error}")))?;
    let candidate = canonical_root.join(relative);
    let canonical = candidate.canonicalize().map_err(|error| {
        RenderError::io(candidate, format!("resolve annotation asset: {error}"))
    })?;
    if !canonical.starts_with(&canonical_root) {
        return Err(RenderError::invalid(format!(
            "annotation asset {} escapes the project directory",
            relative.display()
        )));
    }
    Ok(canonical)
}

fn annotation_rect(annotation: &Annotation, scale: f64) -> Option<Rect> {
    let geometry = &annotation.geometry;
    if !geometry.x.is_finite()
        || !geometry.y.is_finite()
        || !geometry.width.is_finite()
        || !geometry.height.is_finite()
        || geometry.width <= 0.0
        || geometry.height <= 0.0
    {
        return None;
    }
    Rect::from_xywh(
        (geometry.x * scale) as f32,
        (geometry.y * scale) as f32,
        (geometry.width * scale) as f32,
        (geometry.height * scale) as f32,
    )
}

/// Returns conservative document-space bounds for every pixel an annotation
/// can affect. These bounds are used before a document annotation is shifted
/// into a stripe-local canvas, so stroke widths, arrow heads, rotations, and
/// effect halos cannot make an annotation disappear at a stripe edge.
pub(crate) fn authoritative_annotation_bounds(
    annotation: &Annotation,
    scale: f64,
) -> Option<(f64, f64, f64, f64)> {
    if !scale.is_finite() || scale <= 0.0 {
        return None;
    }
    let points = annotation_geometry_points(annotation, scale)?;
    let center = (
        annotation.geometry.x + annotation.geometry.width / 2.0,
        annotation.geometry.y + annotation.geometry.height / 2.0,
    );
    let angle = annotation.geometry.rotation.to_radians();
    let transformed = points
        .iter()
        .map(|&point| rotate_point(point, center, angle))
        .collect::<Vec<_>>();
    let mut left = transformed
        .iter()
        .map(|(x, _)| *x)
        .fold(f64::INFINITY, f64::min);
    let mut top = transformed
        .iter()
        .map(|(_, y)| *y)
        .fold(f64::INFINITY, f64::min);
    let mut right = transformed
        .iter()
        .map(|(x, _)| *x)
        .fold(f64::NEG_INFINITY, f64::max);
    let mut bottom = transformed
        .iter()
        .map(|(_, y)| *y)
        .fold(f64::NEG_INFINITY, f64::max);

    let stroked = matches!(
        annotation.annotation_type,
        AnnotationType::Line
            | AnnotationType::Arrow
            | AnnotationType::FreehandPath
            | AnnotationType::Rectangle
            | AnnotationType::Ellipse
    );
    if stroked {
        let stroke = effective_stroke_width(annotation, scale)? / 2.0;
        left -= stroke;
        top -= stroke;
        right += stroke;
        bottom += stroke;
    }
    let effect_halo = match annotation.annotation_type {
        AnnotationType::BlurRegion => {
            (annotation.style.blur_radius.max(0.0) * scale)
                .round()
                .max(1.0)
                / scale
        }
        AnnotationType::PixelateRegion => {
            (annotation.style.pixelate_block_size.max(0.0) * scale)
                .round()
                .max(1.0)
                / scale
        }
        _ => 0.0,
    };
    left -= effect_halo;
    top -= effect_halo;
    right += effect_halo;
    bottom += effect_halo;
    (left.is_finite() && top.is_finite() && right.is_finite() && bottom.is_finite())
        .then_some((left, top, right, bottom))
}

/// Returns the vertical source padding needed to render an annotation without
/// changing its result when a document is split into horizontal stripes.
pub(crate) fn annotation_stripe_padding(annotation: &Annotation, scale: f64) -> u32 {
    let Some(points) = annotation_geometry_points(annotation, scale) else {
        return 0;
    };
    let center = (
        annotation.geometry.x + annotation.geometry.width / 2.0,
        annotation.geometry.y + annotation.geometry.height / 2.0,
    );
    let angle = annotation.geometry.rotation.to_radians();
    let rotation_padding = points
        .iter()
        .map(|&point| (rotate_point(point, center, angle).1 - point.1).abs())
        .fold(0.0, f64::max);
    let effect_padding = match annotation.annotation_type {
        AnnotationType::BlurRegion => {
            (annotation.style.blur_radius.max(0.0) * scale)
                .round()
                .max(1.0)
                / scale
        }
        AnnotationType::PixelateRegion => {
            (annotation.style.pixelate_block_size.max(0.0) * scale)
                .round()
                .max(1.0)
                / scale
        }
        _ => 0.0,
    };
    ((rotation_padding + effect_padding) * scale)
        .ceil()
        .min(f64::from(u32::MAX)) as u32
}

fn annotation_geometry_points(annotation: &Annotation, scale: f64) -> Option<Vec<(f64, f64)>> {
    let geometry = &annotation.geometry;
    if !geometry.x.is_finite()
        || !geometry.y.is_finite()
        || !geometry.width.is_finite()
        || !geometry.height.is_finite()
        || !geometry.rotation.is_finite()
        || !annotation.style.stroke_width.is_finite()
    {
        return None;
    }
    let mut points = match annotation.annotation_type {
        AnnotationType::Line | AnnotationType::Arrow | AnnotationType::FreehandPath => {
            let points = geometry.points.as_ref()?;
            if points.len() < 2 || points.iter().any(|(x, y)| !x.is_finite() || !y.is_finite()) {
                return None;
            }
            points.clone()
        }
        _ => {
            if geometry.width <= 0.0 || geometry.height <= 0.0 {
                return None;
            }
            vec![
                (geometry.x, geometry.y),
                (geometry.x + geometry.width, geometry.y),
                (geometry.x + geometry.width, geometry.y + geometry.height),
                (geometry.x, geometry.y + geometry.height),
            ]
        }
    };
    if annotation.annotation_type == AnnotationType::Arrow {
        let end = *points.last()?;
        let previous = points[points.len() - 2];
        let angle = (end.1 - previous.1).atan2(end.0 - previous.0);
        let size = (annotation.style.stroke_width.max(0.0) * scale * 4.0).clamp(6.0, 48.0) / scale;
        let wing = 0.55;
        points.push((
            end.0 - size * (angle - wing).cos(),
            end.1 - size * (angle - wing).sin(),
        ));
        points.push((
            end.0 - size * (angle + wing).cos(),
            end.1 - size * (angle + wing).sin(),
        ));
    }
    Some(points)
}

fn effective_stroke_width(annotation: &Annotation, scale: f64) -> Option<f64> {
    annotation
        .style
        .stroke_width
        .is_finite()
        .then_some((annotation.style.stroke_width * scale).max(0.5) / scale)
}

fn rotate_point(point: (f64, f64), center: (f64, f64), angle: f64) -> (f64, f64) {
    let (sin, cos) = angle.sin_cos();
    let dx = point.0 - center.0;
    let dy = point.1 - center.1;
    (
        center.0 + dx * cos - dy * sin,
        center.1 + dx * sin + dy * cos,
    )
}

fn validate_annotation_for_render(annotation: &Annotation) -> Result<(), RenderError> {
    if !annotation.geometry.rotation.is_finite() {
        return Err(RenderError::invalid(format!(
            "annotation {} has a non-finite rotation",
            annotation.id
        )));
    }
    if annotation.geometry.rotation != 0.0
        && matches!(
            annotation.annotation_type,
            AnnotationType::BlurRegion
                | AnnotationType::PixelateRegion
                | AnnotationType::GenerativeRemoval
        )
    {
        return Err(RenderError::invalid(format!(
            "annotation {} uses rotation for an effect that only supports axis-aligned geometry",
            annotation.id
        )));
    }
    Ok(())
}

pub(crate) fn validate_annotations_for_render(
    annotations: &[Annotation],
) -> Result<(), RenderError> {
    annotations
        .iter()
        .filter(|annotation| annotation.visible)
        .try_for_each(validate_annotation_for_render)
}

fn annotation_transform(annotation: &Annotation, scale: f64) -> Transform {
    let geometry = &annotation.geometry;
    if geometry.rotation == 0.0 || !geometry.rotation.is_finite() {
        return Transform::identity();
    }
    let center_x = (geometry.x + geometry.width / 2.0) * scale;
    let center_y = (geometry.y + geometry.height / 2.0) * scale;
    Transform::from_rotate_at(geometry.rotation as f32, center_x as f32, center_y as f32)
}

fn scaled_points(annotation: &Annotation, scale: f64) -> Option<Vec<(f32, f32)>> {
    let points = annotation.geometry.points.as_ref()?;
    if points.len() < 2 || points.iter().any(|(x, y)| !x.is_finite() || !y.is_finite()) {
        return None;
    }
    Some(
        points
            .iter()
            .map(|(x, y)| ((*x * scale) as f32, (*y * scale) as f32))
            .collect(),
    )
}

fn polyline(points: &[(f32, f32)]) -> Option<TinyPath> {
    let mut builder = PathBuilder::new();
    builder.move_to(points[0].0, points[0].1);
    for point in &points[1..] {
        builder.line_to(point.0, point.1);
    }
    builder.finish()
}

fn fill_optional(
    pixmap: &mut Pixmap,
    path: &TinyPath,
    annotation: &Annotation,
    transform: Transform,
) {
    if annotation.style.fill_color.is_none() {
        return;
    }
    let paint = annotation_paint(annotation, true);
    pixmap.fill_path(path, &paint, tiny_skia::FillRule::Winding, transform, None);
}

fn stroke_path(
    pixmap: &mut Pixmap,
    path: &TinyPath,
    annotation: &Annotation,
    scale: f64,
    transform: Transform,
) {
    let paint = annotation_paint(annotation, false);
    let stroke = Stroke {
        width: (annotation.style.stroke_width * scale).max(0.5) as f32,
        ..Stroke::default()
    };
    pixmap.stroke_path(path, &paint, &stroke, transform, None);
}

fn draw_arrow_head(
    pixmap: &mut Pixmap,
    points: &[(f32, f32)],
    annotation: &Annotation,
    scale: f64,
    transform: Transform,
) {
    let end = points[points.len() - 1];
    let previous = points[points.len() - 2];
    let angle = (end.1 - previous.1).atan2(end.0 - previous.0);
    let size = (annotation.style.stroke_width * scale * 4.0).clamp(6.0, 48.0) as f32;
    let wing = 0.55f32;
    let left = (
        end.0 - size * (angle - wing).cos(),
        end.1 - size * (angle - wing).sin(),
    );
    let right = (
        end.0 - size * (angle + wing).cos(),
        end.1 - size * (angle + wing).sin(),
    );
    let mut builder = PathBuilder::new();
    builder.move_to(end.0, end.1);
    builder.line_to(left.0, left.1);
    builder.line_to(right.0, right.1);
    builder.close();
    if let Some(path) = builder.finish() {
        let paint = annotation_paint(annotation, false);
        pixmap.fill_path(&path, &paint, tiny_skia::FillRule::Winding, transform, None);
    }
}

fn annotation_paint(annotation: &Annotation, fill: bool) -> Paint<'static> {
    let source = if fill {
        annotation
            .style
            .fill_color
            .as_deref()
            .unwrap_or(&annotation.style.color)
    } else {
        &annotation.style.color
    };
    let color = parse_color(source).unwrap_or([255, 0, 0, 255]);
    let mut paint = Paint::default();
    paint.set_color_rgba8(
        color[0],
        color[1],
        color[2],
        opacity(annotation, f64::from(color[3]) / 255.0),
    );
    paint
}

fn opacity(annotation: &Annotation, multiplier: f64) -> u8 {
    (annotation.style.opacity.clamp(0.0, 1.0) * multiplier.clamp(0.0, 1.0) * 255.0).round() as u8
}

fn parse_color(hex: &str) -> Result<[u8; 4], ()> {
    let hex = hex.trim_start_matches('#');
    match hex.len() {
        6 => Ok([
            u8::from_str_radix(&hex[0..2], 16).map_err(|_| ())?,
            u8::from_str_radix(&hex[2..4], 16).map_err(|_| ())?,
            u8::from_str_radix(&hex[4..6], 16).map_err(|_| ())?,
            255,
        ]),
        8 => Ok([
            u8::from_str_radix(&hex[0..2], 16).map_err(|_| ())?,
            u8::from_str_radix(&hex[2..4], 16).map_err(|_| ())?,
            u8::from_str_radix(&hex[4..6], 16).map_err(|_| ())?,
            u8::from_str_radix(&hex[6..8], 16).map_err(|_| ())?,
        ]),
        _ => Err(()),
    }
}

fn clipped_bounds(rect: Rect, width: u32, height: u32) -> (u32, u32, u32, u32) {
    let left = rect.left().floor().max(0.0).min(width as f32) as u32;
    let top = rect.top().floor().max(0.0).min(height as f32) as u32;
    let right = rect.right().ceil().max(0.0).min(width as f32) as u32;
    let bottom = rect.bottom().ceil().max(0.0).min(height as f32) as u32;
    (left, top, right, bottom)
}

/// Blurs the region plus a halo of `radius` document pixels around it. The
/// kernel samples the original pixels (clamped only by the pixmap bounds), so
/// content outside the region contributes to pixels inside it and the blur
/// visibly extends beyond the region edge.
fn apply_box_blur(
    pixmap: &mut Pixmap,
    rect: Rect,
    radius: u32,
    cache: &mut AnnotationAssetCache,
) -> Result<(), RenderError> {
    let width = pixmap.width();
    let height = pixmap.height();
    let radius = radius.max(1);
    let Some(halo_rect) = Rect::from_xywh(
        rect.left() - radius as f32,
        rect.top() - radius as f32,
        rect.width() + 2.0 * radius as f32,
        rect.height() + 2.0 * radius as f32,
    ) else {
        return Ok(());
    };
    let (left, top, right, bottom) = clipped_bounds(halo_rect, width, height);
    if left >= right || top >= bottom {
        return Ok(());
    }

    // Keep scratch storage to the blur halo instead of copying the whole
    // canvas. Two one-dimensional passes avoid the square-kernel cost.
    let expanded_left = left.saturating_sub(radius);
    let expanded_top = top.saturating_sub(radius);
    let expanded_right = right.saturating_add(radius).min(width);
    let expanded_bottom = bottom.saturating_add(radius).min(height);
    let expanded_width = expanded_right.saturating_sub(expanded_left) as usize;
    let expanded_height = expanded_bottom.saturating_sub(expanded_top) as usize;
    let Some(intermediate_len) = expanded_width.checked_mul(expanded_height) else {
        return Ok(());
    };
    let scratch_bytes = intermediate_len.checked_mul(4).ok_or_else(|| {
        RenderError::invalid("blur scratch memory estimate overflows this platform")
    })?;
    let _scratch_reservation = cache.reserve_scratch(scratch_bytes)?;
    let mut horizontal = vec![[0u8; 4]; intermediate_len];

    {
        let source = pixmap.pixels();
        for y in expanded_top..expanded_bottom {
            for x in expanded_left..expanded_right {
                let sample_left = x.saturating_sub(radius);
                let sample_right = x.saturating_add(radius).min(width - 1);
                let mut totals = [0u64; 4];
                for sample_x in sample_left..=sample_right {
                    let color = source[(y * width + sample_x) as usize].demultiply();
                    for (total, channel) in totals.iter_mut().zip([
                        color.red(),
                        color.green(),
                        color.blue(),
                        color.alpha(),
                    ]) {
                        *total += u64::from(channel);
                    }
                }
                let count = u64::from(sample_right - sample_left + 1);
                let averaged = totals.map(|total| (total / count) as u8);
                let index =
                    ((y - expanded_top) as usize * expanded_width) + (x - expanded_left) as usize;
                horizontal[index] = averaged;
            }
        }
    }

    for y in top..bottom {
        let sample_top = y.saturating_sub(radius).max(expanded_top);
        let sample_bottom = y.saturating_add(radius).min(expanded_bottom - 1);
        for x in left..right {
            let mut totals = [0u64; 4];
            for sample_y in sample_top..=sample_bottom {
                let index = ((sample_y - expanded_top) as usize * expanded_width)
                    + (x - expanded_left) as usize;
                for (total, channel) in totals.iter_mut().zip(horizontal[index]) {
                    *total += u64::from(channel);
                }
            }
            let count = u64::from(sample_bottom - sample_top + 1);
            let averaged = totals.map(|total| (total / count) as u8);
            pixmap.pixels_mut()[(y * width + x) as usize] =
                ColorU8::from_rgba(averaged[0], averaged[1], averaged[2], averaged[3])
                    .premultiply();
        }
    }
    Ok(())
}

/// Pixelates the region plus a halo of one block around it: blocks that
/// straddle the region edge are averaged over the pixels they overlap in the
/// expanded footprint, so the effect bleeds out to the document-anchored block
/// grid instead of restarting at each stripe's top-left corner.
fn apply_pixelate(pixmap: &mut Pixmap, rect: Rect, block_size: u32, anchor_x: f32, anchor_y: f32) {
    let width = pixmap.width();
    let height = pixmap.height();
    let block_size = block_size.max(1);
    if !anchor_x.is_finite() || !anchor_y.is_finite() {
        return;
    }
    let block = i64::from(block_size);
    let halo_left = f64::from(rect.left()) - f64::from(block_size);
    let halo_top = f64::from(rect.top()) - f64::from(block_size);
    let halo_right = f64::from(rect.right()) + f64::from(block_size);
    let halo_bottom = f64::from(rect.bottom()) + f64::from(block_size);
    let first_x = floor_div((halo_left + f64::from(anchor_x)).floor() as i64, block) * block;
    let first_y = floor_div((halo_top + f64::from(anchor_y)).floor() as i64, block) * block;
    let last_x = floor_div((halo_right + f64::from(anchor_x)).ceil() as i64 - 1, block) * block;
    let last_y = floor_div((halo_bottom + f64::from(anchor_y)).ceil() as i64 - 1, block) * block;
    if first_x > last_x || first_y > last_y {
        return;
    }

    let mut block_y = first_y;
    while block_y <= last_y {
        let Some(block_bottom) = block_y.checked_add(block) else {
            break;
        };
        let local_top = ((block_y as f64 - f64::from(anchor_y)).floor() as i64)
            .clamp(0, i64::from(height)) as u32;
        let local_bottom = ((block_bottom as f64 - f64::from(anchor_y)).ceil() as i64)
            .clamp(0, i64::from(height)) as u32;
        let mut block_x = first_x;
        while block_x <= last_x {
            let Some(block_right) = block_x.checked_add(block) else {
                break;
            };
            let local_left = ((block_x as f64 - f64::from(anchor_x)).floor() as i64)
                .clamp(0, i64::from(width)) as u32;
            let local_right = ((block_right as f64 - f64::from(anchor_x)).ceil() as i64)
                .clamp(0, i64::from(width)) as u32;
            if local_left >= local_right || local_top >= local_bottom {
                block_x = block_right;
                continue;
            }
            let mut totals = [0u64; 4];
            let mut count = 0u64;
            for y in local_top..local_bottom {
                for x in local_left..local_right {
                    let color = pixmap.pixels()[(y * width + x) as usize].demultiply();
                    for (total, channel) in totals.iter_mut().zip([
                        color.red(),
                        color.green(),
                        color.blue(),
                        color.alpha(),
                    ]) {
                        *total += u64::from(channel);
                    }
                    count += 1;
                }
            }
            let averaged = totals.map(|total| (total / count) as u8);
            let replacement =
                ColorU8::from_rgba(averaged[0], averaged[1], averaged[2], averaged[3])
                    .premultiply();
            for y in local_top..local_bottom {
                for x in local_left..local_right {
                    pixmap.pixels_mut()[(y * width + x) as usize] = replacement;
                }
            }
            block_x = block_right;
        }
        block_y = block_bottom;
    }
}

fn floor_div(value: i64, divisor: i64) -> i64 {
    value.div_euclid(divisor)
}

#[cfg(test)]
mod tests {
    use image::{Rgba, RgbaImage};
    use stitch_core::{AnnotationGeometry, AnnotationStyle};
    use uuid::Uuid;

    use super::*;

    fn annotation(annotation_type: AnnotationType) -> Annotation {
        Annotation {
            id: Uuid::new_v4(),
            annotation_type,
            geometry: AnnotationGeometry {
                x: 0.0,
                y: 0.0,
                width: 8.0,
                height: 8.0,
                points: None,
                rotation: 0.0,
            },
            style: AnnotationStyle {
                color: "#ff0000".into(),
                stroke_width: 1.0,
                fill_color: None,
                font_size: None,
                opacity: 1.0,
                blur_radius: 4.0,
                pixelate_block_size: 8.0,
            },
            text: None,
            z_order: 0,
            visible: true,
        }
    }

    #[test]
    fn render_annotations_preserves_translucent_pixels() {
        let mut image = RgbaImage::from_pixel(2, 2, Rgba([100, 150, 200, 128]));

        render_annotations(&mut image, &[], 1.0);

        assert_eq!(image.get_pixel(0, 0).0, [100, 149, 199, 128]);
    }

    #[test]
    fn generative_removal_is_bounded_deterministic_and_uses_surrounding_pixels() {
        let mut first = RgbaImage::from_fn(32, 24, |x, y| {
            Rgba([
                ((x * 19 + y * 7 + x * y) % 251) as u8,
                ((y * 23 + x * x + 3) % 251) as u8,
                ((x * 11 + y * y * 5) % 251) as u8,
                255,
            ])
        });
        let mut second = first.clone();
        let mut entry = annotation(AnnotationType::GenerativeRemoval);
        entry.geometry = AnnotationGeometry {
            x: 8.0,
            y: 6.0,
            width: 12.0,
            height: 8.0,
            ..AnnotationGeometry::default()
        };
        let original = first.get_pixel(12, 10).0;
        render_annotations(&mut first, &[entry.clone()], 1.0);
        render_annotations(&mut second, &[entry], 1.0);
        assert_ne!(first.get_pixel(12, 10).0, original);
        assert_eq!(first, second);
    }

    #[test]
    fn blur_region_changes_a_high_contrast_center_pixel() {
        let mut image = RgbaImage::from_pixel(8, 8, Rgba([0, 0, 0, 255]));
        image.put_pixel(4, 4, Rgba([255, 255, 255, 255]));

        render_annotations(&mut image, &[annotation(AnnotationType::BlurRegion)], 1.0);

        assert!(image.get_pixel(4, 4).0[0] < 255);
    }

    #[test]
    fn pixelate_region_makes_each_block_uniform() {
        let mut image = RgbaImage::from_fn(8, 8, |x, y| {
            if (x + y) % 2 == 0 {
                Rgba([0, 0, 0, 255])
            } else {
                Rgba([255, 255, 255, 255])
            }
        });

        render_annotations(
            &mut image,
            &[annotation(AnnotationType::PixelateRegion)],
            1.0,
        );

        assert_eq!(image.get_pixel(0, 0), image.get_pixel(7, 7));
    }

    #[test]
    fn invalid_rectangle_is_ignored_instead_of_painting_origin() {
        let mut image = RgbaImage::from_pixel(2, 2, Rgba([255, 255, 255, 255]));
        let mut entry = annotation(AnnotationType::SolidRedaction);
        entry.geometry.width = -1.0;

        render_annotations(&mut image, &[entry], 1.0);

        assert_eq!(image.get_pixel(0, 0).0, [255, 255, 255, 255]);
    }

    #[test]
    fn bundled_font_renders_shaped_text_pixels() {
        let mut image = RgbaImage::from_pixel(96, 48, Rgba([255, 255, 255, 255]));
        let mut entry = annotation(AnnotationType::Text);
        entry.geometry.width = 96.0;
        entry.geometry.height = 48.0;
        entry.style.color = "#123456".into();
        entry.style.font_size = Some(28.0);
        entry.text = Some("Stitch".into());

        render_annotations_with_assets(
            &mut image,
            &[entry],
            1.0,
            None,
            &mut AnnotationAssetCache::default(),
        )
        .expect("bundled text should render");

        assert!(image.pixels().any(|pixel| pixel.0 != [255, 255, 255, 255]));
        assert_eq!(parse_color("#123456"), Ok([0x12, 0x34, 0x56, 0xff]));
    }

    #[test]
    fn image_overlay_resolves_inside_project_and_is_cached() {
        let directory = tempfile::tempdir().expect("temporary directory");
        RgbaImage::from_pixel(2, 2, Rgba([20, 210, 30, 255]))
            .save(directory.path().join("overlay.png"))
            .expect("overlay should save");
        let mut image = RgbaImage::from_pixel(8, 8, Rgba([255, 255, 255, 255]));
        let mut entry = annotation(AnnotationType::ImageOverlay);
        entry.geometry.x = 2.0;
        entry.geometry.y = 2.0;
        entry.geometry.width = 4.0;
        entry.geometry.height = 4.0;
        entry.text = Some("overlay.png".into());
        let mut cache = AnnotationAssetCache::default();

        render_annotations_with_assets(
            &mut image,
            &[entry.clone(), entry],
            1.0,
            Some(directory.path()),
            &mut cache,
        )
        .expect("overlay should render");

        assert_eq!(image.get_pixel(3, 3).0, [20, 210, 30, 255]);
        assert_eq!(cache.images.len(), 1);
    }

    #[test]
    fn blur_halo_reaches_pixels_outside_the_region() {
        let mut image = RgbaImage::from_pixel(20, 20, Rgba([0, 0, 0, 255]));
        for y in 8..=9 {
            for x in 8..=9 {
                image.put_pixel(x, y, Rgba([255, 255, 255, 255]));
            }
        }
        let mut entry = annotation(AnnotationType::BlurRegion);
        entry.geometry.x = 6.0;
        entry.geometry.y = 6.0;
        entry.geometry.width = 4.0;
        entry.geometry.height = 4.0;
        entry.style.blur_radius = 4.0;

        render_annotations(&mut image, &[entry], 1.0);

        let halo_pixel = image.get_pixel(7, 5).0[0];
        let control_pixel = image.get_pixel(1, 1).0[0];
        assert!(
            halo_pixel > control_pixel,
            "halo pixel {halo_pixel} must exceed control {control_pixel}"
        );
        assert_eq!(control_pixel, 0, "pixel far outside must stay untouched");
    }

    #[test]
    fn blur_radius_is_style_driven_not_hardcoded() {
        let mut small_radius = RgbaImage::from_pixel(20, 20, Rgba([0, 0, 0, 255]));
        for y in 8..=9 {
            for x in 8..=9 {
                small_radius.put_pixel(x, y, Rgba([255, 255, 255, 255]));
            }
        }
        let mut entry = annotation(AnnotationType::BlurRegion);
        entry.geometry.x = 6.0;
        entry.geometry.y = 6.0;
        entry.geometry.width = 4.0;
        entry.geometry.height = 4.0;
        entry.style.blur_radius = 1.0;

        render_annotations(&mut small_radius, &[entry.clone()], 1.0);

        assert_eq!(
            small_radius.get_pixel(7, 5).0[0],
            0,
            "a radius-1 blur must not reach a pixel two rows above the region"
        );

        entry.style.blur_radius = 4.0;
        render_annotations(&mut small_radius, &[entry], 1.0);
        assert!(small_radius.get_pixel(7, 5).0[0] > 0);
    }

    #[test]
    fn pixelate_halo_extends_to_the_block_grid() {
        let mut image = RgbaImage::from_pixel(20, 20, Rgba([0, 0, 0, 255]));
        for y in 8..=13 {
            for x in 8..=13 {
                image.put_pixel(x, y, Rgba([255, 255, 255, 255]));
            }
        }
        let mut entry = annotation(AnnotationType::PixelateRegion);
        entry.geometry.x = 6.0;
        entry.geometry.y = 6.0;
        entry.geometry.width = 4.0;
        entry.geometry.height = 4.0;
        entry.style.pixelate_block_size = 2.0;

        render_annotations(&mut image, &[entry], 1.0);

        assert_eq!(
            image.get_pixel(11, 9).0,
            [255, 255, 255, 255],
            "a block straddling the region edge must be written outside the region"
        );
    }

    #[test]
    fn font_chain_covers_latin_and_cjk() {
        let chain = font_chain().expect("font chain loads");
        assert!(chain.len() >= 6, "primary plus five CJK faces");
        assert!(chain[0].covers('A'), "primary face must cover Latin");
        assert!(!chain[0].covers('你'), "Noto Sans must not cover CJK");
        let cjk = chain[1..]
            .iter()
            .position(|face| face.covers('你'))
            .expect("a CJK face must cover the character");
        assert!(chain[1..][cjk].covers('好'));
        assert!(chain[1..][cjk].covers('世'));
        assert!(chain[1..][cjk].covers('界'));
    }

    #[test]
    fn cjk_text_renders_real_glyph_ink_instead_of_notdef_boxes() {
        let mut image = RgbaImage::from_pixel(160, 64, Rgba([255, 255, 255, 255]));
        let mut entry = annotation(AnnotationType::Text);
        entry.geometry.x = 8.0;
        entry.geometry.y = 8.0;
        entry.geometry.width = 144.0;
        entry.geometry.height = 48.0;
        entry.style.font_size = Some(26.0);
        entry.text = Some("你好".into());

        render_annotations(&mut image, &[entry], 1.0);

        let ink = image
            .pixels()
            .filter(|pixel| pixel[0] < 250 || pixel[1] < 250 || pixel[2] < 250)
            .count();
        assert!(
            ink > 200,
            "two CJK glyphs must paint substantial ink, got {ink} pixels"
        );
    }

    #[test]
    fn mixed_latin_and_cjk_run_paints_both_scripts() {
        let mut image = RgbaImage::from_pixel(200, 64, Rgba([255, 255, 255, 255]));
        let mut entry = annotation(AnnotationType::Text);
        entry.geometry.x = 8.0;
        entry.geometry.y = 8.0;
        entry.geometry.width = 184.0;
        entry.geometry.height = 48.0;
        entry.style.font_size = Some(24.0);
        entry.text = Some("Hi 你好".into());

        render_annotations(&mut image, &[entry], 1.0);

        let ink = image
            .pixels()
            .filter(|pixel| pixel[0] < 250 || pixel[1] < 250 || pixel[2] < 250)
            .count();
        assert!(ink > 250, "mixed scripts must paint both, got {ink} pixels");
        // Ink must exist beyond the Latin run (the CJK run).
        let right_ink = image
            .pixels()
            .enumerate()
            .filter(|(index, pixel)| {
                *index % 200 >= 60 && (pixel[0] < 250 || pixel[1] < 250 || pixel[2] < 250)
            })
            .count();
        assert!(
            right_ink > 80,
            "CJK run must paint on the right, got {right_ink}"
        );
    }

    #[test]
    fn text_watermark_tiles_with_configured_opacity() {
        let mut image = RgbaImage::from_pixel(160, 96, Rgba([255, 255, 255, 255]));
        let mut entry = annotation(AnnotationType::Watermark);
        entry.geometry.width = 160.0;
        entry.geometry.height = 96.0;
        entry.style.color = "#000000".into();
        entry.style.font_size = Some(18.0);
        entry.style.opacity = 0.35;
        entry.text = Some("WM".into());

        render_annotations_with_assets(
            &mut image,
            &[entry],
            1.0,
            None,
            &mut AnnotationAssetCache::default(),
        )
        .expect("watermark should render");

        let changed = image
            .pixels()
            .filter(|pixel| pixel.0 != [255, 255, 255, 255])
            .count();
        assert!(
            changed > 20,
            "expected a tiled watermark, got {changed} pixels"
        );
    }

    #[test]
    fn image_overlay_rejects_project_path_escape() {
        let directory = tempfile::tempdir().expect("temporary directory");
        let mut image = RgbaImage::new(8, 8);
        let mut entry = annotation(AnnotationType::ImageOverlay);
        entry.text = Some("../outside.png".into());

        let error = render_annotations_with_assets(
            &mut image,
            &[entry],
            1.0,
            Some(directory.path()),
            &mut AnnotationAssetCache::default(),
        )
        .expect_err("escaping image asset should fail closed");

        assert!(matches!(
            error,
            RenderError::Io { .. } | RenderError::Invalid(_)
        ));
        assert!(
            error.to_string().contains("resolve annotation asset")
                || error.to_string().contains("escapes")
        );
    }
}
