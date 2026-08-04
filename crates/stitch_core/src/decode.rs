//! The single image decode and metadata path used by the Rust engine.
//!
//! Decoding applies EXIF orientation exactly once and returns the original
//! orientation alongside the normalized pixels.  Keeping this in `stitch_core`
//! avoids a dependency cycle (`stitch_formats` already depends on the core
//! project schema); `stitch_formats` re-exports this API for other crates.

use std::fs;
use std::io::{BufReader, Read};
use std::path::Path;

use chrono::{DateTime, NaiveDateTime, Utc};
use image::metadata::Orientation;
use image::{DynamicImage, ImageFormat, ImageReader, Rgba, RgbaImage};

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
pub fn probe_image_metadata(path: &Path) -> Result<ProbedImageMetadata, String> {
    let reader = ImageReader::open(path)
        .map_err(|error| format!("failed to open {}: {error}", path.display()))?
        .with_guessed_format()
        .map_err(|error| format!("failed to inspect {}: {error}", path.display()))?;
    let format = reader
        .format()
        .ok_or_else(|| format!("could not identify image format for {}", path.display()))?;
    let mime_type =
        mime_type_for(format).ok_or_else(|| format!("unsupported image format {:?}", format))?;
    let (width, height) = reader
        .into_dimensions()
        .map_err(|error| format!("failed to read dimensions {}: {error}", path.display()))?;
    let orientation = if format == ImageFormat::Jpeg {
        read_jpeg_exif(path)
            .and_then(|exif| exif.orientation)
            .unwrap_or(1)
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
pub fn decode_image_with_metadata(path: &Path) -> Result<DecodedImage, String> {
    let reader = ImageReader::open(path)
        .map_err(|error| format!("failed to open {}: {error}", path.display()))?
        .with_guessed_format()
        .map_err(|error| format!("failed to inspect {}: {error}", path.display()))?;
    let format = reader
        .format()
        .ok_or_else(|| format!("could not identify image format for {}", path.display()))?;
    let mime_type = mime_type_for(format)
        .ok_or_else(|| format!("unsupported image format {:?}", format))?
        .to_owned();
    let decoder = reader
        .into_decoder()
        .map_err(|error| format!("failed to decode {}: {error}", path.display()))?;
    let exif = read_jpeg_exif(path).unwrap_or_default();
    let mut image = DynamicImage::from_decoder(decoder)
        .map_err(|error| format!("failed to decode {}: {error}", path.display()))?;
    let orientation = exif.orientation.unwrap_or(1);
    apply_orientation(&mut image, orientation);

    let captured_at_utc = exif.captured_at_utc.or_else(|| file_mtime(path));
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

fn mime_type_for(format: ImageFormat) -> Option<&'static str> {
    // Use the decoder's content-sniffed ImageFormat.  Debug formatting is
    // deliberately avoided here so a newly supported format cannot silently
    // become an incorrect MIME type.
    match format {
        ImageFormat::Png => Some("image/png"),
        ImageFormat::Jpeg => Some("image/jpeg"),
        _ => None,
    }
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
/// non-PNG files fall back to a full decode + crop.
pub fn decode_image_region(
    path: &Path,
    x: u32,
    y: u32,
    width: u32,
    height: u32,
) -> Result<RgbaImage, String> {
    if width == 0 || height == 0 {
        return Ok(RgbaImage::new(width, height));
    }

    let file = fs::File::open(path)
        .map_err(|error| format!("failed to open {}: {error}", path.display()))?;
    let signature = read_signature(&file)?;

    if signature.as_slice() != [0x89, b'P', b'N', b'G', b'\r', b'\n', 0x1a, b'\n'] {
        let full = decode_image_with_metadata(path)?.image.into_rgba8();
        let fx = x.min(full.width());
        let fy = y.min(full.height());
        let fw = width.min(full.width().saturating_sub(fx));
        let fh = height.min(full.height().saturating_sub(fy));
        return Ok(image::imageops::crop_imm(&full, fx, fy, fw, fh).to_image());
    }

    let mut decoder = png::Decoder::new(BufReader::new(
        fs::File::open(path)
            .map_err(|error| format!("failed to open {}: {error}", path.display()))?,
    ));
    decoder.set_transformations(
        png::Transformations::ALPHA | png::Transformations::STRIP_16 | png::Transformations::EXPAND,
    );
    let mut reader = decoder
        .read_info()
        .map_err(|error| format!("failed to read PNG header {}: {error}", path.display()))?;
    let img_width = reader.info().width;
    let img_height = reader.info().height;
    if reader.info().interlaced {
        return Err(format!(
            "PNG {} is interlaced; region decoding is unsupported",
            path.display()
        ));
    }
    let (color_type, bit_depth) = reader.output_color_type();
    if bit_depth != png::BitDepth::Eight {
        return Err(format!("PNG {} is not 8-bit", path.display()));
    }
    let x = x.min(img_width);
    let y = y.min(img_height);
    let width = width.min(img_width.saturating_sub(x));
    let height = height.min(img_height.saturating_sub(y));

    let mut output = RgbaImage::new(width, height);
    for source_y in 0..img_height {
        let row = reader
            .next_row()
            .map_err(|error| format!("failed to read PNG row {}: {error}", path.display()))?
            .ok_or_else(|| format!("PNG {} ended early", path.display()))?;
        if source_y < y || source_y >= y.saturating_add(height) {
            continue;
        }
        let out_y = source_y - y;
        let samples = row.data();
        for out_x in 0..width {
            let rgba = png_row_pixel_region(samples, color_type, (x + out_x) as usize)?;
            output.put_pixel(out_x, out_y, rgba);
        }
    }
    Ok(output)
}

fn read_signature(mut file: &fs::File) -> Result<Vec<u8>, String> {
    let mut buffer = [0u8; 8];
    file.read_exact(&mut buffer)
        .map_err(|error| format!("failed to read file signature: {error}"))?;
    Ok(buffer.to_vec())
}

fn png_row_pixel_region(
    samples: &[u8],
    color_type: png::ColorType,
    index: usize,
) -> Result<Rgba<u8>, String> {
    match color_type {
        png::ColorType::Rgba => {
            let offset = index
                .checked_mul(4)
                .ok_or_else(|| "PNG pixel index overflow".to_string())?;
            if offset + 4 > samples.len() {
                return Err("PNG row buffer exhausted".to_string());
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
                .ok_or_else(|| "PNG pixel index overflow".to_string())?;
            if offset + 3 > samples.len() {
                return Err("PNG row buffer exhausted".to_string());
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
                return Err("PNG row buffer exhausted".to_string());
            }
            let value = samples[index];
            Ok(Rgba([value, value, value, 255]))
        }
        png::ColorType::GrayscaleAlpha => {
            let offset = index
                .checked_mul(2)
                .ok_or_else(|| "PNG pixel index overflow".to_string())?;
            if offset + 2 > samples.len() {
                return Err("PNG row buffer exhausted".to_string());
            }
            Ok(Rgba([
                samples[offset],
                samples[offset],
                samples[offset],
                samples[offset + 1],
            ]))
        }
        png::ColorType::Indexed => Err(
            "palette PNG was not expanded to RGBA by the decoder; refusing to misread pixels"
                .to_string(),
        ),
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

fn read_jpeg_exif(path: &Path) -> Option<ExifFields> {
    // Never load the whole file for a non-JPEG input; the signature check
    // happens before any allocation.
    let mut file = fs::File::open(path).ok()?;
    let mut signature = [0u8; 2];
    file.read_exact(&mut signature).ok()?;
    if signature != [0xff, 0xd8] {
        return None;
    }
    drop(file);
    let bytes = fs::read(path).ok()?;
    let mut cursor = 2usize;
    while cursor + 4 <= bytes.len() {
        if bytes[cursor] != 0xff {
            break;
        }
        while cursor < bytes.len() && bytes[cursor] == 0xff {
            cursor += 1;
        }
        let marker = *bytes.get(cursor)?;
        cursor += 1;
        if marker == 0xd9 || marker == 0xda {
            break;
        }
        if marker == 0x01 || (0xd0..=0xd7).contains(&marker) {
            continue;
        }
        let length = u16::from_be_bytes([*bytes.get(cursor)?, *bytes.get(cursor + 1)?]) as usize;
        if length < 2 || cursor + length > bytes.len() {
            break;
        }
        let payload = &bytes[cursor + 2..cursor + length];
        if marker == 0xe1 && payload.starts_with(b"Exif\0\0") {
            return parse_tiff(&payload[6..]);
        }
        cursor += length;
    }
    None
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

        assert!(error.contains("interlaced"));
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
}
