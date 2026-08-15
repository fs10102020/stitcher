//! The single image decode and metadata path used by the Rust engine.
//!
//! Decoding applies EXIF orientation exactly once and returns the original
//! orientation alongside the normalized pixels. Image codecs, metadata, and
//! color normalization are owned by this crate so the algorithm crate remains
//! independent of codec implementation details.

use std::fs;
use std::io::{BufReader, Read};
use std::path::Path;
use std::time::{Duration, SystemTime, UNIX_EPOCH};

use chrono::{DateTime, NaiveDateTime, Utc};
use flate2::read::ZlibDecoder;
use image::metadata::Orientation;
use image::{DynamicImage, ImageDecoder, ImageFormat, ImageReader, Rgba, RgbaImage};
use sha2::{Digest, Sha256};

use crate::color::{
    downconvert_rgba16_to_rgba8, ColorNormalizer, ColorSource, HdrTransfer, MAX_ICC_PROFILE_BYTES,
};
use crate::{FormatError, FormatResult};

const MAX_COLOR_METADATA_BYTES: usize = MAX_ICC_PROFILE_BYTES + 64 * 1024;
const MAX_CONTAINER_PROBE_BYTES: usize = 4 * 1024;
const MAX_AVIF_PROBE_BYTES: usize = 4 * 1024 * 1024;
/// A decoded RGBA8 image at this bound is at most 256 MiB before decoder
/// scratch space. This keeps hostile WebP/AVIF dimensions from turning a
/// header-only import probe into an unbounded allocation on low-memory hosts.
pub const MAX_IMAGE_PIXELS: u64 = 64 * 1024 * 1024;
pub const MAX_IMAGE_DIMENSION: u32 = 100_000;
pub const MAX_DISCOVERY_THUMBNAIL_DIMENSION: u32 = 512;
const DISCOVERY_CACHE_PREFIX: &str = "stitcher-discovery-thumbnail-v1-";
const DISCOVERY_TEMP_PREFIX: &str = ".stitcher-discovery-thumbnail-";
const DISCOVERY_CACHE_RETENTION: Duration = Duration::from_secs(30 * 24 * 60 * 60);

#[derive(Debug, Clone)]
pub struct ImageMetadata {
    pub captured_at_utc: Option<DateTime<Utc>>,
    /// EXIF orientation before normalization, in the 1..=8 EXIF numbering.
    pub orientation: u8,
    /// MIME type detected from the image signature, never from the filename.
    pub mime_type: String,
}

#[derive(Debug, Clone)]
pub struct DecodedImage {
    pub image: DynamicImage,
    pub metadata: ImageMetadata,
    pub format: ImageFormat,
}

/// Header-only metadata used by grouping and discovery. Dimensions are
/// reported after applying EXIF orientation so prefilter decisions match what
/// ingestion will actually store.
#[derive(Debug, Clone, Copy)]
pub struct ProbedImageMetadata {
    pub width: u32,
    pub height: u32,
    pub mime_type: &'static str,
}

/// Read dimensions and MIME from the image signature without decoding pixels.
/// JPEG orientation is applied to the reported dimensions; PNG is assumed
/// upright (matching [`decode_image_with_metadata`]).
pub fn probe_image_metadata(path: &Path) -> FormatResult<ProbedImageMetadata> {
    reject_heif_container(path)?;
    let reader = ImageReader::open(path)
        .map_err(|error| FormatError::io(format!("failed to open {}", path.display()), error))?
        .with_guessed_format()
        .map_err(|error| FormatError::io(format!("failed to inspect {}", path.display()), error))?;
    let format = reader.format().ok_or_else(|| {
        FormatError::unsupported_format(format!(
            "could not identify image format for {}",
            path.display()
        ))
    })?;
    let mime_type = mime_type_for(format).ok_or_else(|| {
        FormatError::unsupported_format(format!("unsupported image format {:?}", format))
    })?;
    let (width, height) = if format == ImageFormat::Avif {
        probe_avif_dimensions(path)?
    } else {
        reader.into_dimensions().map_err(|error| {
            FormatError::image(
                format!("failed to read dimensions {}", path.display()),
                error,
            )
        })?
    };
    validate_image_dimensions(width, height)?;
    let orientation = if format == ImageFormat::Jpeg {
        read_jpeg_exif(path)?.orientation.unwrap_or(1)
    } else {
        1
    };
    let (width, height) = match orientation {
        5..=8 => (height, width),
        _ => (width, height),
    };
    Ok(ProbedImageMetadata {
        width,
        height,
        mime_type,
    })
}

/// Decode an image using its content signature, normalize its EXIF
/// orientation, and collect capture metadata.
pub fn decode_image_with_metadata(path: &Path) -> FormatResult<DecodedImage> {
    reject_heif_container(path)?;
    let reader = ImageReader::open(path)
        .map_err(|error| FormatError::io(format!("failed to open {}", path.display()), error))?
        .with_guessed_format()
        .map_err(|error| FormatError::io(format!("failed to inspect {}", path.display()), error))?;
    let format = reader.format().ok_or_else(|| {
        FormatError::unsupported_format(format!(
            "could not identify image format for {}",
            path.display()
        ))
    })?;
    let mime_type = mime_type_for(format)
        .ok_or_else(|| {
            FormatError::unsupported_format(format!("unsupported image format {:?}", format))
        })?
        .to_owned();
    if format == ImageFormat::Avif {
        let (width, height) = probe_avif_dimensions(path)?;
        validate_image_dimensions(width, height)?;
        return Err(FormatError::unsupported_format(
            "avif_decoder_unavailable: this build has bounded AVIF encoding and probing but no native AV1 decoder",
        ));
    }
    let decoder = reader.into_decoder().map_err(|error| {
        FormatError::image(format!("failed to decode {}", path.display()), error)
    })?;
    let (width, height) = decoder.dimensions();
    validate_image_dimensions(width, height)?;
    let exif = read_jpeg_exif(path)?;
    let mut image = DynamicImage::from_decoder(decoder).map_err(|error| {
        FormatError::image(format!("failed to decode {}", path.display()), error)
    })?;
    let orientation = exif.orientation.unwrap_or(1);
    apply_orientation(&mut image, orientation);

    let captured_at_utc = exif.captured_at_utc.or_else(|| file_mtime(path));
    normalize_decoded(&mut image, path, format)?;
    Ok(DecodedImage {
        image,
        metadata: ImageMetadata {
            captured_at_utc,
            orientation,
            mime_type,
        },
        format,
    })
}

/// Decode and normalize one source, then materialize a bounded PNG in an
/// application-owned cache directory. The cache key includes the canonical
/// source identity, file size, modification time, and requested bound.
pub fn write_bounded_thumbnail(
    source_path: &Path,
    cache_dir: &Path,
    max_dimension: u32,
) -> FormatResult<std::path::PathBuf> {
    if max_dimension == 0 {
        return Err(FormatError::invalid_input(
            "thumbnail dimension must be greater than zero",
        ));
    }
    let max_dimension = max_dimension.min(MAX_DISCOVERY_THUMBNAIL_DIMENSION);
    let source_path = fs::canonicalize(source_path)
        .map_err(|error| FormatError::io("failed to resolve thumbnail source", error))?;
    let metadata = fs::metadata(&source_path)
        .map_err(|error| FormatError::io("failed to inspect thumbnail source", error))?;
    if !metadata.is_file() {
        return Err(FormatError::invalid_input(
            "thumbnail source is not a regular file",
        ));
    }
    let cache_key = discovery_thumbnail_cache_key(&source_path, &metadata, max_dimension)?;

    fs::create_dir_all(cache_dir)
        .map_err(|error| FormatError::io("failed to create thumbnail cache", error))?;
    cleanup_stale_discovery_thumbnails(cache_dir);

    let output_path = cache_dir.join(format!("{DISCOVERY_CACHE_PREFIX}{cache_key}.png"));
    match fs::symlink_metadata(&output_path) {
        Ok(output_metadata) if output_metadata.file_type().is_symlink() => {
            return Err(FormatError::invalid_input(
                "thumbnail cache entry is a symlink",
            ));
        }
        Ok(output_metadata) if !output_metadata.is_file() => {
            return Err(FormatError::invalid_input(
                "thumbnail cache entry is not a regular file",
            ));
        }
        Ok(_) if cached_thumbnail_is_valid(&output_path, max_dimension) => {
            return Ok(output_path);
        }
        Ok(_) => fs::remove_file(&output_path)
            .map_err(|error| FormatError::io("failed to replace invalid thumbnail cache", error))?,
        Err(error) if error.kind() == std::io::ErrorKind::NotFound => {}
        Err(error) => {
            return Err(FormatError::io("failed to inspect thumbnail cache", error));
        }
    }

    let decoded = decode_image_with_metadata(&source_path)?;
    let thumbnail = decoded
        .image
        .thumbnail(max_dimension, max_dimension)
        .to_rgba8();
    let mut temporary = tempfile::Builder::new()
        .prefix(DISCOVERY_TEMP_PREFIX)
        .suffix(".tmp")
        .tempfile_in(cache_dir)
        .map_err(|error| FormatError::io("failed to create thumbnail cache file", error))?;
    DynamicImage::ImageRgba8(thumbnail)
        .write_to(&mut temporary, ImageFormat::Png)
        .map_err(|error| FormatError::image("failed to encode thumbnail", error))?;
    temporary
        .as_file()
        .sync_all()
        .map_err(|error| FormatError::io("failed to flush thumbnail cache file", error))?;
    match temporary.persist(&output_path) {
        Ok(_) => Ok(output_path),
        Err(error)
            if error.error.kind() == std::io::ErrorKind::AlreadyExists
                && cached_thumbnail_is_valid(&output_path, max_dimension) =>
        {
            Ok(output_path)
        }
        Err(error) => Err(FormatError::io(
            "failed to publish thumbnail cache",
            error.error,
        )),
    }
}

fn discovery_thumbnail_cache_key(
    source_path: &Path,
    metadata: &fs::Metadata,
    max_dimension: u32,
) -> FormatResult<String> {
    let modified = metadata
        .modified()
        .map_err(|error| FormatError::io("failed to read thumbnail source metadata", error))?
        .duration_since(UNIX_EPOCH)
        .map_err(|error| {
            FormatError::metadata(format!(
                "thumbnail source modification time is invalid: {error}"
            ))
        })?;
    let mut hasher = Sha256::new();
    hasher.update(b"stitcher-discovery-thumbnail-v1\0");
    hasher.update(source_path.to_string_lossy().as_bytes());
    hasher.update([0]);
    hasher.update(metadata.len().to_le_bytes());
    hasher.update(modified.as_secs().to_le_bytes());
    hasher.update(modified.subsec_nanos().to_le_bytes());
    hasher.update(max_dimension.to_le_bytes());
    Ok(format!("{:x}", hasher.finalize()))
}

fn cached_thumbnail_is_valid(path: &Path, max_dimension: u32) -> bool {
    let Ok(metadata) = fs::symlink_metadata(path) else {
        return false;
    };
    if !metadata.is_file() {
        return false;
    }
    let Ok(reader) = ImageReader::open(path).and_then(|reader| reader.with_guessed_format()) else {
        return false;
    };
    if reader.format() != Some(ImageFormat::Png) {
        return false;
    }
    let Ok((width, height)) = reader.into_dimensions() else {
        return false;
    };
    width > 0 && height > 0 && width.max(height) <= max_dimension
}

fn cleanup_stale_discovery_thumbnails(cache_dir: &Path) {
    let Some(cutoff) = SystemTime::now().checked_sub(DISCOVERY_CACHE_RETENTION) else {
        return;
    };
    let Ok(entries) = fs::read_dir(cache_dir) else {
        return;
    };
    for entry in entries.flatten() {
        let path = entry.path();
        let Some(name) = path.file_name().and_then(|name| name.to_str()) else {
            continue;
        };
        let is_candidate = (name.starts_with(DISCOVERY_CACHE_PREFIX)
            && path.extension().is_some_and(|extension| extension == "png"))
            || (name.starts_with(DISCOVERY_TEMP_PREFIX)
                && path.extension().is_some_and(|extension| extension == "tmp"));
        if !is_candidate {
            continue;
        }
        let Ok(metadata) = fs::symlink_metadata(&path) else {
            continue;
        };
        if !metadata.is_file() {
            continue;
        }
        let Ok(modified) = metadata.modified() else {
            continue;
        };
        if modified <= cutoff {
            let _ = fs::remove_file(path);
        }
    }
}

/// Detect the declared color encoding of an image file, or `None` when it
/// declares sRGB (or nothing) and needs no normalization.
pub fn color_source_for_path(path: &Path) -> FormatResult<Option<ColorSource>> {
    let mut file = fs::File::open(path).map_err(|error| {
        FormatError::io(
            format!("failed to open color metadata {}", path.display()),
            error,
        )
    })?;
    let mut signature = [0u8; 8];
    let length = file.read(&mut signature).map_err(|error| {
        FormatError::io(
            format!("failed to read color metadata {}", path.display()),
            error,
        )
    })?;
    if length == signature.len() && signature == [0x89, b'P', b'N', b'G', b'\r', b'\n', 0x1a, b'\n']
    {
        let bytes = read_png_metadata(path)?;
        return png_color_source_from_bytes(&bytes);
    }
    if length >= 2 && signature[..2] == [0xff, 0xd8] {
        let bytes = read_jpeg_metadata(path)?;
        return Ok(jpeg_icc_from_bytes(&bytes)?
            .as_deref()
            .map(ColorSource::from_icc));
    }
    Ok(None)
}

/// Detect the declared color encoding and normalize the decoded pixels into
/// the sRGB working space. Decoding already handled EXIF orientation; this
/// runs on top of it so managed copies and hashes always describe working
/// space pixels.
fn normalize_decoded(
    image: &mut DynamicImage,
    path: &Path,
    format: ImageFormat,
) -> FormatResult<()> {
    let source = match format {
        ImageFormat::Png | ImageFormat::Jpeg => color_source_for_path(path)?,
        _ => None,
    };
    let source = source.unwrap_or(ColorSource::Srgb);
    let normalizer = source.build();
    if source.is_identity() {
        if !matches!(image, DynamicImage::ImageRgba8(_)) {
            *image = DynamicImage::ImageRgba8(image.to_rgba8());
        }
        return Ok(());
    }
    match &normalizer {
        ColorNormalizer::Hdr(transfer) => {
            let rgba16 = image.to_rgba16();
            let mut rgba8 = RgbaImage::new(image.width(), image.height());
            normalizer.apply_rgba16_to_rgba8(&rgba16, rgba8.as_mut(), *transfer);
            *image = DynamicImage::ImageRgba8(rgba8);
        }
        _ => {
            let mut rgba8 = image.to_rgba8();
            normalizer.apply_rgba8(rgba8.as_mut());
            *image = DynamicImage::ImageRgba8(rgba8);
        }
    }
    Ok(())
}

/// Read the PNG color declaration chunks (`iCCP`, `gAMA`, `sRGB`, `cICP`)
/// from the header, without decoding pixels.
fn png_color_source(path: &Path) -> FormatResult<Option<ColorSource>> {
    let bytes = read_png_metadata(path)?;
    png_color_source_from_bytes(&bytes)
}

fn read_png_metadata(path: &Path) -> FormatResult<Vec<u8>> {
    let mut file = fs::File::open(path).map_err(|error| {
        FormatError::io(
            format!("failed to open PNG metadata {}", path.display()),
            error,
        )
    })?;
    let mut signature = [0u8; 8];
    file.read_exact(&mut signature).map_err(|error| {
        FormatError::io(
            format!("failed to read PNG metadata {}", path.display()),
            error,
        )
    })?;
    if signature != [0x89, b'P', b'N', b'G', b'\r', b'\n', 0x1a, b'\n'] {
        return Err(FormatError::metadata(
            "PNG metadata has an invalid signature",
        ));
    }
    let mut bytes = signature.to_vec();
    loop {
        let mut header = [0u8; 8];
        match file.read_exact(&mut header) {
            Ok(()) => {}
            Err(error) if error.kind() == std::io::ErrorKind::UnexpectedEof => {
                return Err(FormatError::metadata("PNG color metadata is truncated"));
            }
            Err(error) => {
                return Err(FormatError::io("failed to read PNG color metadata", error));
            }
        }
        let length =
            u32::from_be_bytes(header[..4].try_into().map_err(|_| {
                FormatError::metadata("PNG color metadata has an invalid chunk length")
            })?) as usize;
        if &header[4..] == b"IDAT" {
            break;
        }
        let chunk_size = length.checked_add(4).ok_or_else(|| {
            FormatError::metadata("PNG color metadata chunk size overflows this platform")
        })?;
        let total_size = bytes
            .len()
            .checked_add(header.len())
            .ok_or_else(|| {
                FormatError::metadata("PNG color metadata size overflows this platform")
            })?
            .checked_add(chunk_size)
            .ok_or_else(|| {
                FormatError::metadata("PNG color metadata size overflows this platform")
            })?;
        if total_size > MAX_COLOR_METADATA_BYTES {
            return Err(FormatError::metadata(
                "PNG color metadata exceeds the supported size",
            ));
        }
        bytes.extend_from_slice(&header);
        let mut chunk = vec![0u8; chunk_size];
        match file.read_exact(&mut chunk) {
            Ok(()) => {}
            Err(error) if error.kind() == std::io::ErrorKind::UnexpectedEof => {
                return Err(FormatError::metadata("PNG color metadata is truncated"));
            }
            Err(error) => {
                return Err(FormatError::io("failed to read PNG color metadata", error));
            }
        }
        bytes.extend_from_slice(&chunk);
        if &header[4..] == b"IEND" {
            break;
        }
    }
    Ok(bytes)
}

fn read_jpeg_metadata(path: &Path) -> FormatResult<Vec<u8>> {
    let mut file = fs::File::open(path).map_err(|error| {
        FormatError::io(
            format!("failed to open JPEG metadata {}", path.display()),
            error,
        )
    })?;
    let mut signature = [0u8; 2];
    file.read_exact(&mut signature).map_err(|error| {
        FormatError::io(
            format!("failed to read JPEG metadata {}", path.display()),
            error,
        )
    })?;
    if signature != [0xff, 0xd8] {
        return Err(FormatError::metadata(
            "JPEG metadata has an invalid signature",
        ));
    }
    let mut bytes = signature.to_vec();
    loop {
        let mut prefix = [0u8; 1];
        match file.read_exact(&mut prefix) {
            Ok(()) => {}
            Err(error) if error.kind() == std::io::ErrorKind::UnexpectedEof => break,
            Err(error) => {
                return Err(FormatError::io("failed to read JPEG color metadata", error));
            }
        }
        if prefix[0] != 0xff {
            break;
        }
        bytes.push(prefix[0]);
        let mut marker = [0u8; 1];
        file.read_exact(&mut marker).map_err(|error| {
            FormatError::metadata(format!("JPEG metadata is truncated: {error}"))
        })?;
        while marker[0] == 0xff {
            bytes.push(marker[0]);
            file.read_exact(&mut marker).map_err(|error| {
                FormatError::metadata(format!("JPEG metadata is truncated: {error}"))
            })?;
        }
        bytes.push(marker[0]);
        if marker[0] == 0xd9 || marker[0] == 0xda {
            break;
        }
        if marker[0] == 0x01 || (0xd0..=0xd7).contains(&marker[0]) {
            continue;
        }
        let mut length_bytes = [0u8; 2];
        file.read_exact(&mut length_bytes).map_err(|error| {
            FormatError::metadata(format!("JPEG metadata is truncated: {error}"))
        })?;
        let length = u16::from_be_bytes(length_bytes) as usize;
        if length < 2 {
            return Err(FormatError::metadata(
                "JPEG metadata has an invalid segment length",
            ));
        }
        let payload_size = length - 2;
        let total_size = bytes
            .len()
            .checked_add(2)
            .and_then(|size| size.checked_add(payload_size))
            .ok_or_else(|| {
                FormatError::metadata("JPEG color metadata size overflows this platform")
            })?;
        if total_size > MAX_COLOR_METADATA_BYTES {
            return Err(FormatError::metadata(
                "JPEG color metadata exceeds the supported size",
            ));
        }
        bytes.extend_from_slice(&length_bytes);
        let mut payload = vec![0u8; payload_size];
        file.read_exact(&mut payload).map_err(|error| {
            FormatError::metadata(format!("JPEG metadata is truncated: {error}"))
        })?;
        bytes.extend_from_slice(&payload);
    }
    Ok(bytes)
}

fn png_color_source_from_bytes(bytes: &[u8]) -> FormatResult<Option<ColorSource>> {
    if !bytes.starts_with(&[0x89, b'P', b'N', b'G', b'\r', b'\n', 0x1a, b'\n']) {
        return Ok(None);
    }
    let mut cursor = 8usize;
    let mut iccp = None;
    let mut gamma = None;
    let mut srgb = false;
    let mut cicp = None;
    while cursor + 8 <= bytes.len() {
        let length =
            u32::from_be_bytes(bytes[cursor..cursor + 4].try_into().map_err(|_| {
                FormatError::metadata("PNG color metadata has an invalid chunk length")
            })?) as usize;
        let kind = &bytes[cursor + 4..cursor + 8];
        let start = cursor + 8;
        let end = start.checked_add(length).ok_or_else(|| {
            FormatError::metadata("PNG color metadata chunk size overflows this platform")
        })?;
        if end > bytes.len() {
            return Err(FormatError::metadata("PNG color metadata is truncated"));
        }
        let data = &bytes[start..end];
        match kind {
            b"iCCP" => {
                if iccp.is_some() {
                    return Err(FormatError::metadata(
                        "PNG contains more than one iCCP color profile",
                    ));
                }
                let split = data
                    .iter()
                    .position(|byte| *byte == 0)
                    .ok_or_else(|| FormatError::metadata("PNG iCCP profile name is missing"))?;
                let name_end = split + 1;
                if !(1..=79).contains(&split) || data.get(name_end) != Some(&0) {
                    return Err(FormatError::metadata(
                        "PNG iCCP profile metadata is invalid",
                    ));
                }
                iccp = Some(inflate_icc_profile(&data[name_end + 1..])?);
            }
            b"gAMA" => {
                if data.len() != 4 {
                    return Err(FormatError::metadata("PNG gAMA metadata is invalid"));
                }
                let raw = u32::from_be_bytes(
                    data.try_into()
                        .map_err(|_| FormatError::metadata("PNG gAMA metadata is invalid"))?,
                );
                gamma = Some(f64::from(raw) / 100_000.0);
            }
            b"sRGB" => {
                if data.len() != 1 {
                    return Err(FormatError::metadata("PNG sRGB metadata is invalid"));
                }
                srgb = true;
            }
            b"cICP" => {
                if data.len() != 4 {
                    return Err(FormatError::metadata("PNG cICP metadata is invalid"));
                }
                cicp = Some((data[0], data[1]));
            }
            b"IDAT" => break,
            _ => {}
        }
        cursor = end.checked_add(4).ok_or_else(|| {
            FormatError::metadata("PNG color metadata size overflows this platform")
        })?;
    }
    if let Some(profile) = iccp {
        return Ok(Some(ColorSource::from_icc(&profile)));
    }
    if let Some((primaries, transfer)) = cicp {
        let hdr = match (primaries, transfer) {
            (9, 16) => Some(HdrTransfer::Pq),
            (9, 18) => Some(HdrTransfer::Hlg),
            (1, 16) => Some(HdrTransfer::PqBt709),
            (1, 18) => Some(HdrTransfer::HlgBt709),
            _ => None,
        };
        if let Some(transfer) = hdr {
            return Ok(Some(ColorSource::Hdr(transfer)));
        }
    }
    if srgb {
        return Ok(Some(ColorSource::Srgb));
    }
    if let Some(gamma) = gamma {
        if (gamma - 0.454_55).abs() < 0.02 {
            return Ok(Some(ColorSource::Srgb));
        }
        return Ok(Some(ColorSource::Gamma(gamma)));
    }
    Ok(None)
}

fn inflate_icc_profile(compressed: &[u8]) -> FormatResult<Vec<u8>> {
    if compressed.len() > MAX_ICC_PROFILE_BYTES {
        return Err(FormatError::metadata(
            "embedded ICC profile exceeds the supported size",
        ));
    }
    let decoder = ZlibDecoder::new(compressed);
    let mut profile = Vec::new();
    decoder
        .take((MAX_ICC_PROFILE_BYTES + 1) as u64)
        .read_to_end(&mut profile)
        .map_err(|error| {
            FormatError::metadata(format!("embedded ICC profile is invalid: {error}"))
        })?;
    if profile.len() > MAX_ICC_PROFILE_BYTES {
        return Err(FormatError::metadata(
            "embedded ICC profile exceeds the supported size",
        ));
    }
    Ok(profile)
}

/// Read a JPEG ICC profile from its `APP2` segments (concatenated in
/// sequence order), if present.
fn jpeg_icc_from_bytes(bytes: &[u8]) -> FormatResult<Option<Vec<u8>>> {
    if !bytes.starts_with(&[0xff, 0xd8]) {
        return Ok(None);
    }
    let mut cursor = 2usize;
    let mut segments: Option<Vec<Option<Vec<u8>>>> = None;
    let mut total_profile_bytes = 0usize;
    while cursor + 4 <= bytes.len() {
        if bytes[cursor] != 0xff {
            break;
        }
        while cursor < bytes.len() && bytes[cursor] == 0xff {
            cursor += 1;
        }
        let marker = *bytes
            .get(cursor)
            .ok_or_else(|| FormatError::metadata("JPEG color metadata is truncated"))?;
        cursor += 1;
        if marker == 0xd9 || marker == 0xda {
            break;
        }
        if marker == 0x01 || (0xd0..=0xd7).contains(&marker) {
            continue;
        }
        let length = u16::from_be_bytes([
            *bytes
                .get(cursor)
                .ok_or_else(|| FormatError::metadata("JPEG color metadata is truncated"))?,
            *bytes
                .get(cursor + 1)
                .ok_or_else(|| FormatError::metadata("JPEG color metadata is truncated"))?,
        ]) as usize;
        if length < 2 || cursor + length > bytes.len() {
            return Err(FormatError::metadata(
                "JPEG color metadata segment is invalid",
            ));
        }
        let payload = &bytes[cursor + 2..cursor + length];
        if marker == 0xe2 && payload.len() >= 14 && payload.starts_with(b"ICC_PROFILE\0") {
            let sequence = payload[12];
            let count = payload[13];
            if count == 0 || sequence == 0 || sequence > count {
                return Err(FormatError::metadata(
                    "JPEG ICC profile sequence is invalid",
                ));
            }
            if segments.is_none() {
                segments = Some(vec![None; count as usize]);
            }
            let profile_segments = segments
                .as_mut()
                .ok_or_else(|| FormatError::metadata("JPEG ICC profile segments are invalid"))?;
            if profile_segments.len() != count as usize
                || profile_segments[sequence as usize - 1].is_some()
            {
                return Err(FormatError::metadata(
                    "JPEG ICC profile segments are duplicated or inconsistent",
                ));
            }
            total_profile_bytes = total_profile_bytes
                .checked_add(payload.len() - 14)
                .ok_or_else(|| {
                    FormatError::metadata("JPEG ICC profile size overflows this platform")
                })?;
            if total_profile_bytes > MAX_ICC_PROFILE_BYTES {
                return Err(FormatError::metadata(
                    "embedded ICC profile exceeds the supported size",
                ));
            }
            profile_segments[sequence as usize - 1] = Some(payload[14..].to_vec());
        }
        cursor += length;
    }
    let Some(segments) = segments else {
        return Ok(None);
    };
    if segments.iter().any(Option::is_none) {
        return Err(FormatError::metadata(
            "JPEG ICC profile is missing one or more segments",
        ));
    }
    let mut profile = Vec::with_capacity(total_profile_bytes);
    for data in segments.into_iter().flatten() {
        profile.extend_from_slice(&data);
    }
    Ok(Some(profile))
}

fn mime_type_for(format: ImageFormat) -> Option<&'static str> {
    // Use the decoder's content-sniffed ImageFormat.  Debug formatting is
    // deliberately avoided here so a newly supported format cannot silently
    // become an incorrect MIME type.
    match format {
        ImageFormat::Png => Some("image/png"),
        ImageFormat::Jpeg => Some("image/jpeg"),
        ImageFormat::WebP => Some("image/webp"),
        ImageFormat::Avif => Some("image/avif"),
        _ => None,
    }
}

fn validate_image_dimensions(width: u32, height: u32) -> FormatResult<()> {
    let pixels = u64::from(width)
        .checked_mul(u64::from(height))
        .ok_or_else(|| FormatError::invalid_input("image dimensions overflow"))?;
    if width == 0
        || height == 0
        || width > MAX_IMAGE_DIMENSION
        || height > MAX_IMAGE_DIMENSION
        || pixels > MAX_IMAGE_PIXELS
    {
        return Err(FormatError::invalid_input(format!(
            "image_dimensions_too_large: {width}x{height} exceeds the bounded image limit"
        )));
    }
    Ok(())
}

fn reject_heif_container(path: &Path) -> FormatResult<()> {
    let mut file = fs::File::open(path)
        .map_err(|error| FormatError::io(format!("failed to open {}", path.display()), error))?;
    let mut header = vec![0u8; MAX_CONTAINER_PROBE_BYTES];
    let length = file
        .read(&mut header)
        .map_err(|error| FormatError::io(format!("failed to inspect {}", path.display()), error))?;
    header.truncate(length);
    if is_heif_ftyp(&header) {
        return Err(FormatError::unsupported_format(
            "heif_decoder_unavailable: this build has no native HEIF decoder; the source was not relabeled as JPEG",
        ));
    }
    Ok(())
}

fn is_heif_ftyp(header: &[u8]) -> bool {
    if header.len() < 16 || &header[4..8] != b"ftyp" {
        return false;
    }
    if matches!(&header[8..12], b"avif" | b"avis") {
        return false;
    }
    let is_heif_brand = |brand: &[u8]| {
        matches!(
            brand,
            b"heic"
                | b"heix"
                | b"hevc"
                | b"hevx"
                | b"heim"
                | b"heis"
                | b"hevm"
                | b"hevs"
                | b"mif1"
                | b"msf1"
        )
    };
    is_heif_brand(&header[8..12]) || header[16..].chunks_exact(4).any(is_heif_brand)
}

/// Read AVIF dimensions from the bounded ISO-BMFF `ispe` property without
/// requiring a native AV1 decoder. The decoder remains a separate capability;
/// probing must still be content-based and must not allocate the whole file.
fn probe_avif_dimensions(path: &Path) -> FormatResult<(u32, u32)> {
    let metadata = fs::metadata(path)
        .map_err(|error| FormatError::io("failed to inspect AVIF metadata", error))?;
    let length = metadata.len().min(MAX_AVIF_PROBE_BYTES as u64) as usize;
    let file = fs::File::open(path)
        .map_err(|error| FormatError::io("failed to open AVIF metadata", error))?;
    let mut bytes = Vec::with_capacity(length);
    file.take(length as u64)
        .read_to_end(&mut bytes)
        .map_err(|error| FormatError::io("failed to read AVIF metadata", error))?;
    for index in 0..bytes.len().saturating_sub(16) {
        if bytes.get(index..index + 4) != Some(b"ispe") {
            continue;
        }
        let Some(width_bytes) = bytes.get(index + 8..index + 12) else {
            continue;
        };
        let Some(height_bytes) = bytes.get(index + 12..index + 16) else {
            continue;
        };
        let width = u32::from_be_bytes(width_bytes.try_into().expect("slice length"));
        let height = u32::from_be_bytes(height_bytes.try_into().expect("slice length"));
        if width > 0 && height > 0 {
            return Ok((width, height));
        }
    }
    Err(FormatError::unsupported_format(
        "AVIF dimensions are unavailable in the bounded container header",
    ))
}

fn apply_orientation(image: &mut DynamicImage, value: u8) {
    match value {
        2 => image.apply_orientation(Orientation::FlipHorizontal),
        3 => image.apply_orientation(Orientation::Rotate180),
        4 => image.apply_orientation(Orientation::FlipVertical),
        5 => image.apply_orientation(Orientation::Rotate90FlipH),
        6 => image.apply_orientation(Orientation::Rotate90),
        7 => image.apply_orientation(Orientation::Rotate270FlipH),
        8 => image.apply_orientation(Orientation::Rotate270),
        _ => {}
    }
}

/// Decode a rectangular region from a PNG file without loading the entire
/// image into memory. The region is clipped to the image bounds and
/// non-PNG files fall back to a full decode + crop. Color declarations
/// (ICC, gamma, cICP) are honored: HDR transfers decode at 16 bits and are
/// tone mapped into the sRGB working space.
pub fn decode_image_region(
    path: &Path,
    x: u32,
    y: u32,
    width: u32,
    height: u32,
) -> FormatResult<RgbaImage> {
    if width == 0 || height == 0 {
        return Ok(RgbaImage::new(width, height));
    }

    let file = fs::File::open(path)
        .map_err(|error| FormatError::io(format!("failed to open {}", path.display()), error))?;
    let signature = read_signature(&file)?;

    if signature.as_slice() != [0x89, b'P', b'N', b'G', b'\r', b'\n', 0x1a, b'\n'] {
        let full = decode_image_with_metadata(path)?.image.into_rgba8();
        let fx = x.min(full.width());
        let fy = y.min(full.height());
        let fw = width.min(full.width().saturating_sub(fx));
        let fh = height.min(full.height().saturating_sub(fy));
        return Ok(image::imageops::crop_imm(&full, fx, fy, fw, fh).to_image());
    }

    let color_source = png_color_source(path)?.unwrap_or(ColorSource::Srgb);
    let hdr = matches!(color_source, ColorSource::Hdr(_));
    let transformations = png::Transformations::ALPHA | png::Transformations::EXPAND;
    let mut decoder =
        png::Decoder::new(BufReader::new(fs::File::open(path).map_err(|error| {
            FormatError::io(format!("failed to open {}", path.display()), error)
        })?));
    decoder.set_transformations(transformations);
    let mut reader = decoder.read_info().map_err(|error| {
        FormatError::encoding(
            format!("failed to read PNG header {}", path.display()),
            error,
        )
    })?;
    let img_width = reader.info().width;
    let img_height = reader.info().height;
    if reader.info().interlaced {
        return Err(FormatError::unsupported_format(format!(
            "PNG {} is interlaced; region decoding is unsupported",
            path.display()
        )));
    }
    let (color_type, bit_depth) = reader.output_color_type();
    let sixteen_bit = bit_depth == png::BitDepth::Sixteen;
    if !sixteen_bit && bit_depth != png::BitDepth::Eight {
        return Err(FormatError::unsupported_format(format!(
            "PNG {} is not 8/16-bit",
            path.display()
        )));
    }
    let x = x.min(img_width);
    let y = y.min(img_height);
    let width = width.min(img_width.saturating_sub(x));
    let height = height.min(img_height.saturating_sub(y));

    let normalizer = color_source.build();
    let mut output = RgbaImage::new(width, height);
    if sixteen_bit {
        let end_y = y.saturating_add(height).min(img_height);
        for source_y in 0..end_y {
            let row = reader
                .next_row()
                .map_err(|error| {
                    FormatError::encoding(
                        format!("failed to read PNG row {}", path.display()),
                        error,
                    )
                })?
                .ok_or_else(|| {
                    FormatError::encoding(
                        format!("PNG {} ended early", path.display()),
                        std::io::Error::new(
                            std::io::ErrorKind::UnexpectedEof,
                            "PNG row stream ended early",
                        ),
                    )
                })?;
            if source_y < y {
                continue;
            }
            let out_y = source_y - y;
            let samples = row.data();
            let mut row16 = vec![0u16; width as usize * 4];
            for out_x in 0..width {
                let rgba = png_row_pixel_region16(samples, color_type, (x + out_x) as usize)?;
                row16[out_x as usize * 4] = rgba[0];
                row16[out_x as usize * 4 + 1] = rgba[1];
                row16[out_x as usize * 4 + 2] = rgba[2];
                row16[out_x as usize * 4 + 3] = rgba[3];
            }
            let mut row8 = vec![0u8; width as usize * 4];
            match &normalizer {
                ColorNormalizer::Hdr(transfer) => {
                    normalizer.apply_rgba16_to_rgba8(&row16, &mut row8, *transfer);
                }
                _ => downconvert_rgba16_to_rgba8(&row16, &mut row8),
            }
            for out_x in 0..width {
                output.put_pixel(
                    out_x,
                    out_y,
                    Rgba([
                        row8[out_x as usize * 4],
                        row8[out_x as usize * 4 + 1],
                        row8[out_x as usize * 4 + 2],
                        row8[out_x as usize * 4 + 3],
                    ]),
                );
            }
        }
    } else {
        let end_y = y.saturating_add(height).min(img_height);
        for source_y in 0..end_y {
            let row = reader
                .next_row()
                .map_err(|error| {
                    FormatError::encoding(
                        format!("failed to read PNG row {}", path.display()),
                        error,
                    )
                })?
                .ok_or_else(|| {
                    FormatError::encoding(
                        format!("PNG {} ended early", path.display()),
                        std::io::Error::new(
                            std::io::ErrorKind::UnexpectedEof,
                            "PNG row stream ended early",
                        ),
                    )
                })?;
            if source_y < y {
                continue;
            }
            let out_y = source_y - y;
            let samples = row.data();
            for out_x in 0..width {
                let rgba = png_row_pixel_region(samples, color_type, (x + out_x) as usize)?;
                output.put_pixel(out_x, out_y, rgba);
            }
        }
    }
    if !sixteen_bit || !hdr {
        normalizer.apply_rgba8(output.as_mut());
    }
    Ok(output)
}

fn png_row_pixel_region16(
    samples: &[u8],
    color_type: png::ColorType,
    index: usize,
) -> FormatResult<[u16; 4]> {
    let sample = |offset: usize| -> FormatResult<u16> {
        let pair = samples
            .get(offset..offset + 2)
            .ok_or_else(|| FormatError::invalid_input("PNG row buffer exhausted"))?;
        Ok(u16::from_be_bytes([pair[0], pair[1]]))
    };
    match color_type {
        png::ColorType::Rgba => {
            let offset = index
                .checked_mul(8)
                .ok_or_else(|| FormatError::invalid_input("PNG pixel index overflow"))?;
            Ok([
                sample(offset)?,
                sample(offset + 2)?,
                sample(offset + 4)?,
                sample(offset + 6)?,
            ])
        }
        png::ColorType::Rgb => {
            let offset = index
                .checked_mul(6)
                .ok_or_else(|| FormatError::invalid_input("PNG pixel index overflow"))?;
            Ok([
                sample(offset)?,
                sample(offset + 2)?,
                sample(offset + 4)?,
                65_535,
            ])
        }
        png::ColorType::Grayscale => {
            let offset = index
                .checked_mul(2)
                .ok_or_else(|| FormatError::invalid_input("PNG pixel index overflow"))?;
            let value = sample(offset)?;
            Ok([value, value, value, 65_535])
        }
        png::ColorType::GrayscaleAlpha => {
            let offset = index
                .checked_mul(4)
                .ok_or_else(|| FormatError::invalid_input("PNG pixel index overflow"))?;
            let value = sample(offset)?;
            Ok([value, value, value, sample(offset + 2)?])
        }
        png::ColorType::Indexed => Err(FormatError::invalid_input(
            "palette PNG was not expanded to RGBA by the decoder; refusing to misread pixels",
        )),
    }
}

fn read_signature(mut file: &fs::File) -> FormatResult<Vec<u8>> {
    let mut buffer = [0u8; 8];
    file.read_exact(&mut buffer)
        .map_err(|error| FormatError::io("failed to read file signature", error))?;
    Ok(buffer.to_vec())
}

fn png_row_pixel_region(
    samples: &[u8],
    color_type: png::ColorType,
    index: usize,
) -> FormatResult<Rgba<u8>> {
    match color_type {
        png::ColorType::Rgba => {
            let offset = index
                .checked_mul(4)
                .ok_or_else(|| FormatError::invalid_input("PNG pixel index overflow"))?;
            if offset + 4 > samples.len() {
                return Err(FormatError::invalid_input("PNG row buffer exhausted"));
            }
            Ok(Rgba([
                samples[offset],
                samples[offset + 1],
                samples[offset + 2],
                samples[offset + 3],
            ]))
        }
        png::ColorType::Rgb => {
            let offset = index
                .checked_mul(3)
                .ok_or_else(|| FormatError::invalid_input("PNG pixel index overflow"))?;
            if offset + 3 > samples.len() {
                return Err(FormatError::invalid_input("PNG row buffer exhausted"));
            }
            Ok(Rgba([
                samples[offset],
                samples[offset + 1],
                samples[offset + 2],
                255,
            ]))
        }
        png::ColorType::Grayscale => {
            if index >= samples.len() {
                return Err(FormatError::invalid_input("PNG row buffer exhausted"));
            }
            let value = samples[index];
            Ok(Rgba([value, value, value, 255]))
        }
        png::ColorType::GrayscaleAlpha => {
            let offset = index
                .checked_mul(2)
                .ok_or_else(|| FormatError::invalid_input("PNG pixel index overflow"))?;
            if offset + 2 > samples.len() {
                return Err(FormatError::invalid_input("PNG row buffer exhausted"));
            }
            Ok(Rgba([
                samples[offset],
                samples[offset],
                samples[offset],
                samples[offset + 1],
            ]))
        }
        png::ColorType::Indexed => Err(FormatError::invalid_input(
            "palette PNG was not expanded to RGBA by the decoder; refusing to misread pixels",
        )),
    }
}

fn file_mtime(path: &Path) -> Option<DateTime<Utc>> {
    fs::metadata(path)
        .ok()
        .and_then(|metadata| metadata.modified().ok())
        .map(DateTime::<Utc>::from)
}

#[derive(Default)]
struct ExifFields {
    orientation: Option<u8>,
    captured_at_utc: Option<DateTime<Utc>>,
}

fn read_jpeg_exif(path: &Path) -> FormatResult<ExifFields> {
    // Never load the whole file for a non-JPEG input; the signature check
    // happens before any allocation.
    let mut file = fs::File::open(path).map_err(|error| {
        FormatError::io(
            format!("failed to open EXIF metadata {}", path.display()),
            error,
        )
    })?;
    let mut signature = [0u8; 2];
    if let Err(error) = file.read_exact(&mut signature) {
        if error.kind() == std::io::ErrorKind::UnexpectedEof {
            return Ok(ExifFields::default());
        }
        return Err(FormatError::io(
            format!("failed to read EXIF metadata {}", path.display()),
            error,
        ));
    }
    if signature != [0xff, 0xd8] {
        return Ok(ExifFields::default());
    }
    drop(file);
    let bytes = fs::read(path).map_err(|error| {
        FormatError::io(
            format!("failed to read EXIF metadata {}", path.display()),
            error,
        )
    })?;
    let mut cursor = 2usize;
    while cursor + 4 <= bytes.len() {
        if bytes[cursor] != 0xff {
            break;
        }
        while cursor < bytes.len() && bytes[cursor] == 0xff {
            cursor += 1;
        }
        let Some(marker) = bytes.get(cursor).copied() else {
            break;
        };
        cursor += 1;
        if marker == 0xd9 || marker == 0xda {
            break;
        }
        if marker == 0x01 || (0xd0..=0xd7).contains(&marker) {
            continue;
        }
        let Some(length_bytes) = bytes.get(cursor..cursor + 2) else {
            break;
        };
        let length = u16::from_be_bytes([length_bytes[0], length_bytes[1]]) as usize;
        if length < 2 || cursor + length > bytes.len() {
            break;
        }
        let payload = &bytes[cursor + 2..cursor + length];
        if marker == 0xe1 && payload.starts_with(b"Exif\0\0") {
            return parse_tiff(&payload[6..]).ok_or_else(|| {
                FormatError::metadata(format!("invalid EXIF metadata in {}", path.display()))
            });
        }
        cursor += length;
    }
    Ok(ExifFields::default())
}

#[derive(Clone, Copy)]
enum Endian {
    Little,
    Big,
}

impl Endian {
    fn u16(self, bytes: &[u8]) -> Option<u16> {
        let pair = [*bytes.first()?, *bytes.get(1)?];
        Some(match self {
            Self::Little => u16::from_le_bytes(pair),
            Self::Big => u16::from_be_bytes(pair),
        })
    }

    fn u32(self, bytes: &[u8]) -> Option<u32> {
        let word = [
            *bytes.first()?,
            *bytes.get(1)?,
            *bytes.get(2)?,
            *bytes.get(3)?,
        ];
        Some(match self {
            Self::Little => u32::from_le_bytes(word),
            Self::Big => u32::from_be_bytes(word),
        })
    }
}

fn parse_tiff(bytes: &[u8]) -> Option<ExifFields> {
    let endian = match bytes.get(0..2)? {
        b"II" => Endian::Little,
        b"MM" => Endian::Big,
        _ => return None,
    };
    if endian.u16(bytes.get(2..4)?)? != 42 {
        return None;
    }
    let ifd_offset = endian.u32(bytes.get(4..8)?)? as usize;
    let (orientation, exif_offset) = parse_ifd(bytes, endian, ifd_offset)?;
    let captured_at_utc =
        exif_offset.and_then(|offset| parse_datetime_original(bytes, endian, offset));
    Some(ExifFields {
        orientation,
        captured_at_utc,
    })
}

fn parse_ifd(bytes: &[u8], endian: Endian, offset: usize) -> Option<(Option<u8>, Option<usize>)> {
    let count = endian.u16(bytes.get(offset..offset + 2)?)? as usize;
    let mut orientation = None;
    let mut exif_offset = None;
    for index in 0..count {
        let start = offset.checked_add(2 + index.checked_mul(12)?)?;
        let entry = bytes.get(start..start + 12)?;
        let tag = endian.u16(&entry[0..2])?;
        let kind = endian.u16(&entry[2..4])?;
        let count = endian.u32(&entry[4..8])?;
        let value = &entry[8..12];
        match tag {
            0x0112 if kind == 3 && count >= 1 => {
                orientation = endian.u16(value).map(|value| value as u8);
            }
            0x8769 if kind == 4 && count == 1 => {
                exif_offset = endian.u32(value).map(|value| value as usize);
            }
            _ => {}
        }
    }
    Some((
        orientation.filter(|value| (1..=8).contains(value)),
        exif_offset,
    ))
}

fn parse_datetime_original(bytes: &[u8], endian: Endian, offset: usize) -> Option<DateTime<Utc>> {
    let count = endian.u16(bytes.get(offset..offset + 2)?)? as usize;
    for index in 0..count {
        let start = offset.checked_add(2 + index.checked_mul(12)?)?;
        let entry = bytes.get(start..start + 12)?;
        if endian.u16(&entry[0..2])? != 0x9003 || endian.u16(&entry[2..4])? != 2 {
            continue;
        }
        let size = endian.u32(&entry[4..8])? as usize;
        let data_offset = endian.u32(&entry[8..12])? as usize;
        let text = bytes.get(data_offset..data_offset.checked_add(size)?)?;
        let text = std::str::from_utf8(text).ok()?.trim_matches('\0').trim();
        let naive = NaiveDateTime::parse_from_str(text, "%Y:%m:%d %H:%M:%S").ok()?;
        return Some(DateTime::<Utc>::from_naive_utc_and_offset(naive, Utc));
    }
    None
}

#[cfg(test)]
mod tests {
    use super::*;
    use image::codecs::jpeg::JpegEncoder;
    use image::{GenericImageView, ImageBuffer, Rgb};
    use std::io::Cursor;
    use tempfile::tempdir;

    fn jpeg_with_exif() -> Vec<u8> {
        let image = ImageBuffer::from_fn(3, 2, |x, y| {
            Rgb([x as u8 * 40, y as u8 * 80, (x + y) as u8 * 20])
        });
        let mut jpeg = Vec::new();
        JpegEncoder::new_with_quality(Cursor::new(&mut jpeg), 95)
            .encode_image(&image)
            .expect("encode jpeg");

        // Little-endian TIFF with IFD0 orientation=6 and an Exif IFD with a
        // DateTimeOriginal field. Offsets are relative to the TIFF header.
        let mut tiff = Vec::new();
        tiff.extend_from_slice(b"II\x2a\x00\x08\x00\x00\x00");
        tiff.extend_from_slice(&2u16.to_le_bytes());
        tiff.extend_from_slice(&0x0112u16.to_le_bytes());
        tiff.extend_from_slice(&3u16.to_le_bytes());
        tiff.extend_from_slice(&1u32.to_le_bytes());
        tiff.extend_from_slice(&6u16.to_le_bytes());
        tiff.extend_from_slice(&[0, 0]);
        tiff.extend_from_slice(&0x8769u16.to_le_bytes());
        tiff.extend_from_slice(&4u16.to_le_bytes());
        tiff.extend_from_slice(&1u32.to_le_bytes());
        tiff.extend_from_slice(&38u32.to_le_bytes());
        tiff.extend_from_slice(&[0; 4]);
        tiff.extend_from_slice(&1u16.to_le_bytes());
        tiff.extend_from_slice(&0x9003u16.to_le_bytes());
        tiff.extend_from_slice(&2u16.to_le_bytes());
        tiff.extend_from_slice(&20u32.to_le_bytes());
        tiff.extend_from_slice(&56u32.to_le_bytes());
        tiff.extend_from_slice(&[0; 4]);
        tiff.extend_from_slice(b"2024:01:02 03:04:05\0");

        let mut exif = b"Exif\0\0".to_vec();
        exif.extend_from_slice(&tiff);
        let length = u16::try_from(exif.len() + 2).expect("small APP1");
        let mut output = vec![0xff, 0xd8, 0xff, 0xe1];
        output.extend_from_slice(&length.to_be_bytes());
        output.extend_from_slice(&exif);
        output.extend_from_slice(&jpeg[2..]);
        output
    }

    #[test]
    fn decodes_metadata_and_normalizes_exif_orientation() {
        let directory = tempdir().expect("tempdir");
        let path = directory.path().join("camera-upload.bin");
        std::fs::write(&path, jpeg_with_exif()).expect("write jpeg");

        let decoded = decode_image_with_metadata(&path).expect("decode");
        assert_eq!(decoded.metadata.mime_type, "image/jpeg");
        assert_eq!(decoded.metadata.orientation, 6);
        assert_eq!(decoded.image.dimensions(), (2, 3));
        assert_eq!(
            decoded
                .metadata
                .captured_at_utc
                .expect("capture time")
                .to_rfc3339(),
            "2024-01-02T03:04:05+00:00"
        );
    }

    #[test]
    fn falls_back_to_file_mtime_when_capture_time_is_absent() {
        let directory = tempdir().expect("tempdir");
        let path = directory.path().join("capture.png");
        let image = ImageBuffer::from_pixel(2, 3, Rgb([20u8, 30, 40]));
        image.save(&path).expect("write png");

        let decoded = decode_image_with_metadata(&path).expect("decode");
        assert_eq!(decoded.metadata.mime_type, "image/png");
        assert_eq!(decoded.metadata.orientation, 1);
        assert_eq!(decoded.image.color(), image::ColorType::Rgba8);
        assert!(decoded.metadata.captured_at_utc.is_some());
    }

    #[test]
    fn region_decode_rejects_interlaced_png_instead_of_misreading_passes() {
        let directory = tempdir().expect("tempdir");
        let path = directory.path().join("interlaced.png");
        // 1x1 grayscale interlaced PNG: IHDR interlace flag is 1 (Adam7).
        std::fs::write(&path, interlaced_png_bytes()).expect("write interlaced png");

        let error = decode_image_region(&path, 0, 0, 1, 1)
            .expect_err("interlaced PNG region decode must be rejected");

        assert!(error.to_string().contains("interlaced"));
    }

    #[test]
    fn region_decode_stops_after_requested_rows() {
        let directory = tempdir().expect("tempdir");
        let path = directory.path().join("truncated-after-first-row.png");
        let mut raw = vec![0u8];
        raw.extend_from_slice(&[10, 20, 30, 255]);
        fs::write(&path, png_with_chunks(1, 3, 8, &deflate(&raw), &[]))
            .expect("write truncated PNG");

        let region = decode_image_region(&path, 0, 0, 1, 1).expect("first row is decodable");

        assert_eq!(region.get_pixel(0, 0).0, [10, 20, 30, 255]);
    }

    /// Minimal 1x1 8-bit grayscale PNG with interlace method Adam7.
    fn interlaced_png_bytes() -> Vec<u8> {
        const SIGNATURE: [u8; 8] = [0x89, b'P', b'N', b'G', b'\r', b'\n', 0x1a, b'\n'];
        let ihdr = {
            let mut data = Vec::new();
            data.extend_from_slice(&1u32.to_be_bytes()); // width
            data.extend_from_slice(&1u32.to_be_bytes()); // height
            data.push(8); // bit depth
            data.push(0); // color type: grayscale
            data.push(0); // compression
            data.push(0); // filter
            data.push(1); // interlace: Adam7
            data
        };
        let idat = {
            // zlib stream (deflate, no compression) of filter byte + one pixel.
            let mut data = Vec::new();
            data.extend_from_slice(&[0x78, 0x01, 0x01, 0x01, 0x00, 0xfb, 0xff, 0x12, 0x00]);
            data
        };
        let mut output = SIGNATURE.to_vec();
        let empty: &[u8] = &[];
        for (kind, data) in [
            (&b"IHDR"[..], ihdr.as_slice()),
            (&b"IDAT"[..], idat.as_slice()),
            (&b"IEND"[..], empty),
        ] {
            output.extend_from_slice(&(data.len() as u32).to_be_bytes());
            output.extend_from_slice(kind);
            output.extend_from_slice(data);
            output.extend_from_slice(&crc32(kind, data).to_be_bytes());
        }
        output
    }

    fn crc32(kind: &[u8], data: &[u8]) -> u32 {
        let mut crc = 0xffff_ffffu32;
        for byte in kind.iter().chain(data) {
            crc ^= u32::from(*byte);
            for _ in 0..8 {
                crc = if crc & 1 != 0 {
                    (crc >> 1) ^ 0xedb8_8320
                } else {
                    crc >> 1
                };
            }
        }
        !crc
    }

    #[test]
    fn decodes_indexed_palette_png_expanded_to_rgb() {
        use png::{BitDepth, ColorType, Encoder};
        use std::io::BufWriter;

        let directory = tempdir().expect("tempdir");
        let path = directory.path().join("palette.png");

        // 4x2 palette PNG: palette=[black, red, green, blue], pixels=[0,1,2,3; 3,2,1,0]
        let image_data: Vec<u8> = vec![0, 1, 2, 3, 3, 2, 1, 0];
        let palette: Vec<u8> = vec![0, 0, 0, 255, 0, 0, 0, 255, 0, 0, 0, 255];
        {
            let file = fs::File::create(&path).expect("create");
            let mut encoder = Encoder::new(BufWriter::new(file), 4, 2);
            encoder.set_color(ColorType::Indexed);
            encoder.set_depth(BitDepth::Eight);
            encoder.set_palette(palette);
            let mut writer = encoder.write_header().expect("write header");
            writer.write_image_data(&image_data).expect("write data");
        }

        let region = decode_image_region(&path, 0, 0, 4, 2).expect("decode");
        assert_eq!(region.dimensions(), (4, 2));

        // (0,0) = palette index 0 = black
        let p = region.get_pixel(0, 0);
        assert_eq!((p[0], p[1], p[2], p[3]), (0, 0, 0, 255));
        // (1,0) = palette index 1 = red
        let p = region.get_pixel(1, 0);
        assert_eq!((p[0], p[1], p[2], p[3]), (255, 0, 0, 255));
        // (2,0) = palette index 2 = green
        let p = region.get_pixel(2, 0);
        assert_eq!((p[0], p[1], p[2], p[3]), (0, 255, 0, 255));
        // (3,0) = palette index 3 = blue
        let p = region.get_pixel(3, 0);
        assert_eq!((p[0], p[1], p[2], p[3]), (0, 0, 255, 255));
    }

    /// Hand-rolled RGBA PNG with an extra chunk inserted before `IDAT`.
    fn png_with_chunks(
        width: u32,
        height: u32,
        bit_depth: u8,
        rows: &[u8],
        extra_chunks: &[(&[u8], &[u8])],
    ) -> Vec<u8> {
        let mut ihdr = Vec::new();
        ihdr.extend_from_slice(&width.to_be_bytes());
        ihdr.extend_from_slice(&height.to_be_bytes());
        ihdr.push(bit_depth);
        ihdr.push(6); // RGBA
        ihdr.push(0);
        ihdr.push(0);
        ihdr.push(0);
        let mut output = Vec::new();
        output.extend_from_slice(&[0x89, b'P', b'N', b'G', b'\r', b'\n', 0x1a, b'\n']);
        output.extend_from_slice(&(ihdr.len() as u32).to_be_bytes());
        output.extend_from_slice(b"IHDR");
        output.extend_from_slice(&ihdr);
        output.extend_from_slice(&crc32(b"IHDR", &ihdr).to_be_bytes());
        for (kind, data) in extra_chunks {
            output.extend_from_slice(&(data.len() as u32).to_be_bytes());
            output.extend_from_slice(kind);
            output.extend_from_slice(data);
            output.extend_from_slice(&crc32(kind, data).to_be_bytes());
        }
        for (kind, data) in [(&b"IDAT"[..], rows), (&b"IEND"[..], &[][..])] {
            output.extend_from_slice(&(data.len() as u32).to_be_bytes());
            output.extend_from_slice(kind);
            output.extend_from_slice(data);
            output.extend_from_slice(&crc32(kind, data).to_be_bytes());
        }
        output
    }

    fn deflate(data: &[u8]) -> Vec<u8> {
        use flate2::write::ZlibEncoder;
        use flate2::Compression;
        use std::io::Write;
        let mut encoder = ZlibEncoder::new(Vec::new(), Compression::fast());
        encoder.write_all(data).expect("deflate");
        encoder.finish().expect("finish deflate")
    }

    #[test]
    fn gama_chunk_normalizes_pixels_to_working_space() {
        use std::io::Cursor;
        let directory = tempdir().expect("tempdir");
        let plain = directory.path().join("gamma-plain.png");
        let corrected = directory.path().join("gamma-0.5.png");
        let image = ImageBuffer::from_fn(1, 1, |_, _| Rgba([128u8, 200, 60, 255]));
        {
            let mut bytes = Vec::new();
            image::DynamicImage::ImageRgba8(image.clone())
                .write_to(&mut Cursor::new(&mut bytes), image::ImageFormat::Png)
                .expect("encode png");
            let rows = {
                // filter byte + RGBA row.
                let mut raw = vec![0u8];
                raw.extend_from_slice(image.as_raw());
                deflate(&raw)
            };
            std::fs::write(&plain, png_with_chunks(1, 1, 8, &rows, &[])).expect("write plain");
            std::fs::write(
                &corrected,
                png_with_chunks(
                    1,
                    1,
                    8,
                    &rows,
                    &[(&b"gAMA"[..], &50_000u32.to_be_bytes() as &[u8])],
                ),
            )
            .expect("write corrected");
        }

        let plain_pixel = decode_image_with_metadata(&plain)
            .expect("decode plain")
            .image
            .into_rgba8()
            .get_pixel(0, 0)
            .0;
        assert_eq!(plain_pixel, [128, 200, 60, 255]);

        let corrected_pixel = decode_image_with_metadata(&corrected)
            .expect("decode corrected")
            .image
            .into_rgba8()
            .get_pixel(0, 0)
            .0;
        // gAMA 0.5: linear = sample^2; sRGB re-encode of 0.252 ~ 137.
        assert_eq!(corrected_pixel[0], 137);
        assert_eq!(corrected_pixel[3], 255);
    }

    #[test]
    fn pq_cicp_png_is_tone_mapped_into_srgb() {
        let directory = tempdir().expect("tempdir");
        let path = directory.path().join("pq-16bit.png");
        // One 1x1 16-bit RGBA pixel at code 0.5 (PQ ~101 cd/m^2) + BT.2020.
        let mut raw = vec![0u8];
        for channel in [32767u16, 32767, 32767, 65535] {
            raw.extend_from_slice(&channel.to_be_bytes());
        }
        let rows = deflate(&raw);
        let cicp = [9u8, 16, 0, 1];
        let bytes = png_with_chunks(1, 1, 16, &rows, &[(&b"cICP"[..], &cicp)]);
        std::fs::write(&path, bytes).expect("write pq png");

        let decoded = decode_image_with_metadata(&path).expect("decode pq");
        let pixel = decoded.image.into_rgba8().get_pixel(0, 0).0;
        assert!(
            (100..130).contains(&pixel[0]),
            "PQ mid code must map near an SDR gray, got {:?}",
            pixel
        );
        assert_eq!(pixel[0], pixel[1]);
        assert_eq!(pixel[0], pixel[2]);
        assert_eq!(pixel[3], 255);

        let region = decode_image_region(&path, 0, 0, 1, 1).expect("region decode pq");
        let region_pixel = region.get_pixel(0, 0).0;
        assert_eq!(region_pixel, pixel);
    }

    #[test]
    fn embedded_srgb_icc_profile_decodes_identically() {
        use tintbox::profile::serialize::save_to_mem;
        use tintbox::profile::virtuals::build_srgb_profile;
        let directory = tempdir().expect("tempdir");
        let plain = directory.path().join("icc-plain.png");
        let profiled = directory.path().join("icc-srgb.png");
        let image = ImageBuffer::from_fn(2, 1, |x, _| Rgba([100u8, x as u8 * 80, 40, 255]));
        let mut raw = vec![0u8];
        raw.extend_from_slice(image.as_raw());
        let rows = deflate(&raw);
        std::fs::write(&plain, png_with_chunks(2, 1, 8, &rows, &[])).expect("write plain");

        let profile = build_srgb_profile();
        let profile_bytes = save_to_mem(&profile).expect("serialize profile");
        let mut iccp = vec![b's'.to_ascii_uppercase()];
        iccp.extend_from_slice(b"RGB profile\0");
        iccp.push(0);
        iccp.extend_from_slice(&deflate(&profile_bytes));
        std::fs::write(
            &profiled,
            png_with_chunks(2, 1, 8, &rows, &[(&b"iCCP"[..], &iccp)]),
        )
        .expect("write profiled");

        let plain_pixels = decode_image_with_metadata(&plain)
            .expect("decode plain")
            .image
            .into_rgba8();
        let profiled_pixels = decode_image_with_metadata(&profiled)
            .expect("decode profiled")
            .image
            .into_rgba8();
        assert_eq!(plain_pixels.as_raw(), profiled_pixels.as_raw());
    }

    #[test]
    fn jpeg_icc_metadata_is_read_from_headers_without_loading_scan_data() {
        use image::codecs::jpeg::JpegEncoder;

        let directory = tempdir().expect("tempdir");
        let path = directory.path().join("icc.jpg");
        let image = ImageBuffer::from_pixel(1, 1, Rgb([40u8, 80, 120]));
        let mut jpeg = Vec::new();
        JpegEncoder::new_with_quality(Cursor::new(&mut jpeg), 95)
            .encode_image(&image)
            .expect("encode jpeg");
        let profile = tintbox::profile::virtuals::build_srgb_profile();
        let profile = tintbox::profile::serialize::save_to_mem(&profile).expect("serialize ICC");
        let mut payload = b"ICC_PROFILE\0".to_vec();
        payload.extend_from_slice(&[1, 1]);
        payload.extend_from_slice(&profile);
        let length = u16::try_from(payload.len() + 2).expect("ICC APP2 length");
        let mut bytes = vec![0xff, 0xd8, 0xff, 0xe2];
        bytes.extend_from_slice(&length.to_be_bytes());
        bytes.extend_from_slice(&payload);
        bytes.extend_from_slice(&jpeg[2..]);
        fs::write(&path, bytes).expect("write JPEG");

        assert_eq!(
            color_source_for_path(&path).expect("read color metadata"),
            Some(ColorSource::Srgb)
        );
    }

    #[test]
    fn embedded_p3_icc_profile_transforms_to_srgb() {
        use tintbox::prelude::{CIExyY, CIExyYTriple};
        use tintbox::profile::serialize::save_to_mem;
        use tintbox::profile::virtuals::build_rgb_profile;
        let directory = tempdir().expect("tempdir");
        let path = directory.path().join("icc-p3.png");
        let image = ImageBuffer::from_fn(1, 1, |_, _| Rgba([200u8, 50, 30, 255]));
        let mut raw = vec![0u8];
        raw.extend_from_slice(image.as_raw());
        let rows = deflate(&raw);

        let primaries = CIExyYTriple {
            red: CIExyY {
                x: 0.680,
                y: 0.320,
                yy: 1.0,
            },
            green: CIExyY {
                x: 0.265,
                y: 0.690,
                yy: 1.0,
            },
            blue: CIExyY {
                x: 0.150,
                y: 0.060,
                yy: 1.0,
            },
        };
        let d65 = CIExyY {
            x: 0.3127,
            y: 0.3290,
            yy: 1.0,
        };
        let profile = build_rgb_profile(d65, primaries, &tintbox::curve::build_gamma(2.2), "P3");
        let profile_bytes = save_to_mem(&profile).expect("serialize profile");
        let mut iccp = vec![b'P'.to_ascii_uppercase()];
        iccp.extend_from_slice(b"P3 profile\0");
        iccp.push(0);
        iccp.extend_from_slice(&deflate(&profile_bytes));
        std::fs::write(
            &path,
            png_with_chunks(1, 1, 8, &rows, &[(&b"iCCP"[..], &iccp)]),
        )
        .expect("write p3 png");

        let pixel = decode_image_with_metadata(&path)
            .expect("decode p3")
            .image
            .into_rgba8()
            .get_pixel(0, 0)
            .0;
        let shift = pixel[0].abs_diff(200) + pixel[1].abs_diff(50) + pixel[2].abs_diff(30);
        assert!(shift > 20, "P3 decode must shift pixels, got {pixel:?}");
    }

    fn write_typed_png(
        path: &std::path::Path,
        color_type: png::ColorType,
        bit_depth: png::BitDepth,
        data: &[u8],
    ) {
        use std::io::BufWriter;

        let file = fs::File::create(path).expect("create typed PNG");
        let mut encoder = png::Encoder::new(BufWriter::new(file), 3, 3);
        encoder.set_color(color_type);
        encoder.set_depth(bit_depth);
        let mut writer = encoder.write_header().expect("typed PNG header");
        writer.write_image_data(data).expect("typed PNG data");
    }

    fn big_endian_samples(samples: &[u16]) -> Vec<u8> {
        samples
            .iter()
            .flat_map(|sample| sample.to_be_bytes())
            .collect()
    }

    #[test]
    fn full_and_region_decodes_match_for_supported_png_channel_layouts() {
        let directory = tempdir().expect("tempdir");
        let samples8: Vec<u8> = (0..36).map(|value| value * 7).collect();
        let samples16: Vec<u16> = (0..36)
            .map(|value| (value as u16).wrapping_mul(1_873))
            .collect();
        let layouts = [
            (
                png::ColorType::Grayscale,
                png::BitDepth::Eight,
                samples8[..9].to_vec(),
            ),
            (
                png::ColorType::GrayscaleAlpha,
                png::BitDepth::Eight,
                samples8[..18].to_vec(),
            ),
            (
                png::ColorType::Rgb,
                png::BitDepth::Eight,
                samples8[..27].to_vec(),
            ),
            (png::ColorType::Rgba, png::BitDepth::Eight, samples8.clone()),
            (
                png::ColorType::Grayscale,
                png::BitDepth::Sixteen,
                big_endian_samples(&samples16[..9]),
            ),
            (
                png::ColorType::GrayscaleAlpha,
                png::BitDepth::Sixteen,
                big_endian_samples(&samples16[..18]),
            ),
            (
                png::ColorType::Rgb,
                png::BitDepth::Sixteen,
                big_endian_samples(&samples16[..27]),
            ),
            (
                png::ColorType::Rgba,
                png::BitDepth::Sixteen,
                big_endian_samples(&samples16),
            ),
        ];

        for (index, (color_type, bit_depth, data)) in layouts.iter().enumerate() {
            let path = directory.path().join(format!("layout-{index}.png"));
            write_typed_png(&path, *color_type, *bit_depth, data);
            let full = decode_image_with_metadata(&path)
                .expect("full decode")
                .image
                .into_rgba8();
            let region = decode_image_region(&path, 1, 1, 2, 2).expect("region decode");
            let expected = image::imageops::crop_imm(&full, 1, 1, 2, 2).to_image();
            assert_eq!(region, expected, "layout {color_type:?} {bit_depth:?}");
        }
    }

    #[test]
    fn hdr_cicp_preserves_bt709_and_bt2020_primaries_and_region_equivalence() {
        let directory = tempdir().expect("tempdir");
        let rows = {
            let mut raw = vec![0u8];
            raw.extend_from_slice(&32_767u16.to_be_bytes());
            raw.extend_from_slice(&24_000u16.to_be_bytes());
            raw.extend_from_slice(&12_000u16.to_be_bytes());
            raw.extend_from_slice(&65_535u16.to_be_bytes());
            deflate(&raw)
        };
        let mut decoded = Vec::new();
        for (index, primaries) in [(0, 1u8), (1, 9u8)] {
            let path = directory.path().join(format!("hdr-{index}.png"));
            let cicp = [primaries, 16, 0, 1];
            fs::write(
                &path,
                png_with_chunks(1, 1, 16, &rows, &[(&b"cICP"[..], &cicp)]),
            )
            .expect("write HDR PNG");
            let source = color_source_for_path(&path)
                .expect("read HDR declaration")
                .expect("HDR declaration");
            assert_eq!(
                source,
                ColorSource::Hdr(if primaries == 1 {
                    HdrTransfer::PqBt709
                } else {
                    HdrTransfer::Pq
                })
            );
            let full = decode_image_with_metadata(&path)
                .expect("full HDR decode")
                .image
                .into_rgba8();
            let region = decode_image_region(&path, 0, 0, 1, 1).expect("region HDR decode");
            assert_eq!(region, full);
            decoded.push(full);
        }
        assert_ne!(decoded[0], decoded[1], "HDR primaries must affect output");
    }

    #[test]
    fn committed_video_hdr_probes_are_tone_mapped_into_expected_srgb_pixels() {
        let root =
            std::path::Path::new(env!("CARGO_MANIFEST_DIR")).join("../../fixtures/video/probes");
        let cases = [
            ("pq-first.png", HdrTransfer::Pq, [99, 185, 187]),
            ("hlg-first.png", HdrTransfer::Hlg, [99, 184, 185]),
        ];

        for (name, transfer, expected) in cases {
            let path = root.join(name);
            let source = color_source_for_path(&path)
                .expect("read committed video probe metadata")
                .expect("video probe must declare HDR color");
            assert_eq!(source, ColorSource::Hdr(transfer));
            let image = decode_image_with_metadata(&path)
                .expect("decode committed video probe")
                .image
                .into_rgba8();
            let pixel = image.get_pixel(64, 48).0;
            assert_eq!(&pixel[..3], &expected, "unexpected tone-mapped {name}");
            assert_eq!(pixel[3], 255);
        }
    }

    #[test]
    fn malformed_icc_metadata_is_rejected_without_unbounded_profile_parsing() {
        assert_eq!(
            ColorSource::from_icc(&vec![0u8; MAX_ICC_PROFILE_BYTES + 1]),
            ColorSource::Srgb
        );

        let rows = {
            let mut raw = vec![0u8];
            raw.extend_from_slice(&[10, 20, 30, 255]);
            deflate(&raw)
        };
        let malformed_profile = b"profile\0\0not-a-zlib-stream";
        let bytes = png_with_chunks(1, 1, 8, &rows, &[(&b"iCCP"[..], malformed_profile)]);
        assert!(matches!(
            png_color_source_from_bytes(&bytes),
            Err(FormatError::Metadata(_))
        ));

        let mut oversized_profile = b"profile\0\0".to_vec();
        oversized_profile.extend_from_slice(&deflate(&vec![0u8; MAX_ICC_PROFILE_BYTES + 1]));
        let oversized = png_with_chunks(1, 1, 8, &rows, &[(&b"iCCP"[..], &oversized_profile)]);
        assert!(matches!(
            png_color_source_from_bytes(&oversized),
            Err(FormatError::Metadata(_))
        ));
        assert!(matches!(
            jpeg_icc_from_bytes(&[0xff, 0xd8, 0xff, 0xe2, 0, 3]),
            Err(FormatError::Metadata(_))
        ));
    }

    #[test]
    fn bounded_thumbnail_is_normalized_cached_and_dimension_limited() {
        let directory = tempdir().expect("source directory");
        let cache = tempdir().expect("thumbnail cache");
        let source = directory.path().join("source.png");
        let image: RgbaImage = ImageBuffer::from_fn(1_024, 128, |x, y| {
            Rgba([(x % 251) as u8, (y % 251) as u8, 80u8, 255u8])
        });
        image.save(&source).expect("write source");

        let first = write_bounded_thumbnail(&source, cache.path(), 64).expect("thumbnail");
        let second = write_bounded_thumbnail(&source, cache.path(), 64).expect("cache hit");
        let thumbnail = image::open(&first).expect("read thumbnail");

        assert_eq!(first, second);
        assert!(first.starts_with(cache.path()));
        assert_eq!(thumbnail.width().max(thumbnail.height()), 64);
        assert_eq!(thumbnail.color(), image::ColorType::Rgba8);
    }

    #[test]
    fn bounded_thumbnail_rejects_zero_dimension() {
        let directory = tempdir().expect("source directory");
        let cache = tempdir().expect("thumbnail cache");
        let source = directory.path().join("source.png");
        ImageBuffer::from_pixel(2, 2, Rgba([1u8, 2, 3, 255]))
            .save(&source)
            .expect("write source");

        let error = write_bounded_thumbnail(&source, cache.path(), 0)
            .expect_err("zero thumbnail bound must be rejected");

        assert!(error.to_string().contains("greater than zero"));
    }

    #[test]
    fn bounded_thumbnail_cache_key_changes_when_source_metadata_changes() {
        let directory = tempdir().expect("source directory");
        let cache = tempdir().expect("thumbnail cache");
        let source = directory.path().join("source.png");
        let first_image: RgbaImage = ImageBuffer::from_pixel(128, 32, Rgba([1u8, 2, 3, 255]));
        first_image.save(&source).expect("write first source");
        let first = write_bounded_thumbnail(&source, cache.path(), 32).expect("first thumbnail");

        let second_image: RgbaImage = ImageBuffer::from_pixel(32, 128, Rgba([4u8, 5, 6, 255]));
        second_image.save(&source).expect("write changed source");
        let second = write_bounded_thumbnail(&source, cache.path(), 32).expect("second thumbnail");

        assert_ne!(first, second);
    }

    #[test]
    fn adobe_rgb_icc_transform_matches_lcms2_transicc_reference() {
        // The product decode path (tintbox) must agree with the independent
        // lcms2 reference tool on the same profile bytes. The reference data
        // is committed under fixtures/color-reference and generated by
        // packaging/generate_color_reference.py (transicc -t 1 -b, matching
        // the RelativeColorimetric + black-point-compensation transform the
        // product builds).
        let reference_dir =
            Path::new(env!("CARGO_MANIFEST_DIR")).join("../../fixtures/color-reference");
        let profile_bytes = fs::read(reference_dir.join("adobe-rgb.icc"))
            .expect("adobe-rgb.icc fixture must exist; run packaging/generate_color_reference.py");
        let reference = fs::read_to_string(reference_dir.join("icc-reference.txt"))
            .expect("icc-reference.txt fixture must exist");

        // Rebuild the exact input grid the generator feeds to transicc by
        // parsing the committed reference file ("r g b -> r g b" lines).
        let mut grid = Vec::new();
        let mut expected = Vec::new();
        for line in reference.lines() {
            let (input, output) = line.split_once("->").expect("reference row separator");
            // transicc reports raw (unclipped) values, so negatives and
            // values above 255 mark out-of-gamut channels.
            let parse = |side: &str| -> Vec<i16> {
                side.split_whitespace()
                    .map(|value| value.parse().expect("reference value"))
                    .collect()
            };
            grid.push(parse(input));
            expected.push(parse(output));
        }
        assert_eq!(grid.len(), expected.len());

        let mut raw = vec![0u8];
        for pixel in &grid {
            raw.push(pixel[0] as u8);
            raw.push(pixel[1] as u8);
            raw.push(pixel[2] as u8);
            raw.push(255); // IHDR declares RGBA
        }
        let rows = deflate(&raw);
        let mut iccp = vec![b's'.to_ascii_uppercase()];
        iccp.extend_from_slice(b"Adobe RGB reference\0");
        iccp.push(0);
        iccp.extend_from_slice(&deflate(&profile_bytes));
        let directory = tempdir().expect("tempdir");
        let profiled = directory.path().join("adobe-rgb-grid.png");
        fs::write(
            &profiled,
            png_with_chunks(grid.len() as u32, 1, 8, &rows, &[(&b"iCCP"[..], &iccp)]),
        )
        .expect("write profiled grid");

        let decoded = decode_image_with_metadata(&profiled)
            .expect("decode profiled grid")
            .image
            .into_rgba8();
        let mut worst = 0i16;
        let mut clipped_channels = 0usize;
        for (index, pixel) in decoded.pixels().enumerate() {
            let reference_pixel = &expected[index];
            for channel in 0..3 {
                let raw = reference_pixel[channel];
                let channel_clipped = !(0..=255).contains(&raw);
                let delta = i16::from(pixel[channel]) - raw.clamp(0, 255);
                worst = worst.max(delta.abs());
                if channel_clipped {
                    // Out-of-gamut probe: both implementations must clip at
                    // the sRGB boundary, never wrap.
                    assert!(
                        pixel[channel] == 0 || pixel[channel] == 255,
                        "grid {} channel {}: product {} expected clipping, lcms2 raw {}",
                        index,
                        channel,
                        pixel[channel],
                        raw
                    );
                    clipped_channels += 1;
                } else {
                    assert!(
                        delta.abs() <= 3,
                        "grid {} channel {}: product {} vs lcms2 {} (delta {})",
                        index,
                        channel,
                        pixel[channel],
                        raw,
                        delta
                    );
                }
            }
        }
        assert!(
            worst <= 3,
            "worst channel delta against lcms2 was {worst}; tintbox and lcms2 disagree"
        );
        assert!(
            clipped_channels >= 6,
            "expected at least six out-of-gamut channels, got {clipped_channels}"
        );
    }
}
