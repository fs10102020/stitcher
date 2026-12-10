use std::fs::{self, File};
use std::io::{BufReader, BufWriter, Read, Write};
use std::path::Path;

use flate2::write::ZlibEncoder;

use crate::color::{linear_to_srgb, srgb_to_linear};
use crate::{FormatError, FormatResult};

const PDF_RGB_BUFFER_CAPACITY: usize = 16 * 1024;

pub const MAX_PDF_PAGE_POINTS: f64 = 14_400.0;
type RgbaWriter = Box<dyn FnMut(&mut dyn Write) -> FormatResult<()>>;

/// A page source consumed by [`multipage_pdf_stream`].  The callback writes
/// raw RGBA bytes in row-major order and is invoked once, so callers may back
/// it with a bounded row reader or a temporary spool instead of retaining a
/// complete document in memory.
pub struct PdfPageSource {
    width: u32,
    height: u32,
    write_rgba: RgbaWriter,
}

impl PdfPageSource {
    pub fn from_reader<R>(width: u32, height: u32, mut reader: R) -> Self
    where
        R: Read + 'static,
    {
        Self {
            width,
            height,
            write_rgba: Box::new(move |writer| {
                std::io::copy(&mut reader, writer)
                    .map(|_| ())
                    .map_err(|error| FormatError::io("read PDF page pixels", error))
            }),
        }
    }
}

/// Writes pages one at a time. The callback is called exactly once per page;
/// no page image or compressed image data is retained after that page's PDF
/// objects have been written.
pub fn multipage_pdf_stream<F>(
    page_count: usize,
    path: &Path,
    title: &str,
    mut next_page: F,
) -> FormatResult<()>
where
    F: FnMut(usize) -> FormatResult<PdfPageSource>,
{
    if page_count == 0 {
        return Err(FormatError::invalid_input(
            "cannot generate a PDF without pages",
        ));
    }

    let info_id = page_count
        .checked_mul(3)
        .and_then(|value| value.checked_add(3))
        .ok_or_else(|| FormatError::invalid_input("PDF page count overflows this platform"))?;
    let file = File::create(path).map_err(|error| FormatError::io("create PDF", error))?;
    let mut writer = BufWriter::new(file);
    let mut position = 0u64;
    let mut offsets = vec![0u64; info_id];

    write_counted(&mut writer, &mut position, b"%PDF-1.4\n%\xe2\xe3\xcf\xd3\n")?;
    write_object(
        &mut writer,
        &mut position,
        &mut offsets,
        1,
        b"<< /Type /Catalog /Pages 2 0 R >>",
    )?;
    let kids = (0..page_count)
        .map(|index| format!("{} 0 R", 3 + index * 3))
        .collect::<Vec<_>>()
        .join(" ");
    write_object(
        &mut writer,
        &mut position,
        &mut offsets,
        2,
        format!("<< /Type /Pages /Kids [{kids}] /Count {page_count} >>").as_bytes(),
    )?;

    for index in 0..page_count {
        let mut page = next_page(index)?;
        if page.width == 0 || page.height == 0 {
            return Err(FormatError::invalid_input(
                "PDF pages must have non-zero dimensions",
            ));
        }
        let page_id = 3 + index * 3;
        let content_id = page_id + 1;
        let image_id = page_id + 2;
        let (page_width, page_height) = pdf_page_size(page.width, page.height);
        let page_object = format!(
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 {page_width:.3} {page_height:.3}] \
             /Resources << /XObject << /Im0 {image_id} 0 R >> >> \
             /Contents {content_id} 0 R >>"
        );
        write_object(
            &mut writer,
            &mut position,
            &mut offsets,
            page_id,
            page_object.as_bytes(),
        )?;
        let drawing = format!("q\n{page_width:.3} 0 0 {page_height:.3} 0 0 cm\n/Im0 Do\nQ\n");
        write_stream_object(
            &mut writer,
            &mut position,
            &mut offsets,
            content_id,
            "",
            drawing.as_bytes(),
        )?;

        let (mut spool, spool_path) = temporary_page_spool(path, index)?;
        let compressed_len = flatten_page_to_spool(&mut page, spool.as_file_mut())?;
        let dictionary = format!(
            "/Type /XObject /Subtype /Image /Width {} /Height {} \
             /ColorSpace /DeviceRGB /BitsPerComponent 8 /Filter /FlateDecode",
            page.width, page.height
        );
        write_spooled_stream_object(
            &mut writer,
            &mut position,
            &mut offsets,
            image_id,
            &dictionary,
            &spool_path,
            compressed_len,
        )?;
        drop(spool);
    }

    let info = format!(
        "<< /Title ({}) /Producer (Cross-Platform Stitch) >>",
        escape_pdf_text(title)
    );
    write_object(
        &mut writer,
        &mut position,
        &mut offsets,
        info_id,
        info.as_bytes(),
    )?;

    let xref_position = position;
    write_counted(
        &mut writer,
        &mut position,
        format!("xref\n0 {}\n", offsets.len() + 1).as_bytes(),
    )?;
    write_counted(&mut writer, &mut position, b"0000000000 65535 f \n")?;
    for offset in &offsets {
        write_counted(
            &mut writer,
            &mut position,
            format!("{offset:010} 00000 n \n").as_bytes(),
        )?;
    }
    write_counted(
        &mut writer,
        &mut position,
        format!(
            "trailer\n<< /Size {} /Root 1 0 R /Info {info_id} 0 R >>\nstartxref\n{xref_position}\n%%EOF\n",
            offsets.len() + 1
        )
        .as_bytes(),
    )?;
    writer
        .flush()
        .map_err(|error| FormatError::io("flush PDF", error))
}

fn pdf_page_size(width: u32, height: u32) -> (f64, f64) {
    let width = f64::from(width);
    let height = f64::from(height);
    let scale = (MAX_PDF_PAGE_POINTS / width.max(height)).min(1.0);
    (width * scale, height * scale)
}

/// Produces a standards-compliant zlib stream via `flate2`. Screenshot pixels
/// stay lossless and PDF viewers may recompress the document.
fn escape_pdf_text(value: &str) -> String {
    value
        .replace('\\', "\\\\")
        .replace('(', "\\(")
        .replace(')', "\\)")
        .replace(['\r', '\n'], " ")
}

fn write_object(
    writer: &mut impl Write,
    position: &mut u64,
    offsets: &mut [u64],
    id: usize,
    bytes: &[u8],
) -> FormatResult<()> {
    offsets[id - 1] = *position;
    write_counted(writer, position, format!("{id} 0 obj\n").as_bytes())?;
    write_counted(writer, position, bytes)?;
    write_counted(writer, position, b"\nendobj\n")
}

fn write_stream_object(
    writer: &mut impl Write,
    position: &mut u64,
    offsets: &mut [u64],
    id: usize,
    dictionary: &str,
    data: &[u8],
) -> FormatResult<()> {
    let header = format!("<< {dictionary} /Length {} >>\nstream\n", data.len());
    offsets[id - 1] = *position;
    write_counted(writer, position, format!("{id} 0 obj\n").as_bytes())?;
    write_counted(writer, position, header.as_bytes())?;
    write_counted(writer, position, data)?;
    write_counted(writer, position, b"\nendstream\nendobj\n")
}

fn write_spooled_stream_object(
    writer: &mut impl Write,
    position: &mut u64,
    offsets: &mut [u64],
    id: usize,
    dictionary: &str,
    path: &Path,
    length: u64,
) -> FormatResult<()> {
    let header = format!("<< {dictionary} /Length {length} >>\nstream\n");
    offsets[id - 1] = *position;
    write_counted(writer, position, format!("{id} 0 obj\n").as_bytes())?;
    write_counted(writer, position, header.as_bytes())?;
    let mut input = BufReader::new(
        File::open(path).map_err(|error| FormatError::io("open PDF page spool", error))?,
    );
    let mut buffer = [0u8; 64 * 1024];
    loop {
        let read = input
            .read(&mut buffer)
            .map_err(|error| FormatError::io("read PDF page spool", error))?;
        if read == 0 {
            break;
        }
        write_counted(writer, position, &buffer[..read])?;
    }
    write_counted(writer, position, b"\nendstream\nendobj\n")
}

fn temporary_page_spool(
    destination: &Path,
    index: usize,
) -> FormatResult<(tempfile::NamedTempFile, std::path::PathBuf)> {
    let parent = destination.parent().unwrap_or_else(|| Path::new("."));
    fs::create_dir_all(parent).map_err(|error| FormatError::io("create PDF directory", error))?;
    let name = destination
        .file_name()
        .and_then(|name| name.to_str())
        .unwrap_or("output");
    let file = tempfile::Builder::new()
        .prefix(&format!(".{name}.{index}."))
        .suffix(".pdf-page")
        .tempfile_in(parent)
        .map_err(|error| FormatError::io("reserve temporary PDF page spool", error))?;
    let path = file.path().to_path_buf();
    Ok((file, path))
}

fn flatten_page_to_spool(page: &mut PdfPageSource, file: &mut File) -> FormatResult<u64> {
    let expected_rgba = u64::from(page.width)
        .checked_mul(u64::from(page.height))
        .and_then(|pixels| pixels.checked_mul(4))
        .ok_or_else(|| FormatError::invalid_input("PDF page dimensions overflow this platform"))?;
    let mut zlib = ZlibEncoder::new(BufWriter::new(file), flate2::Compression::default());
    let mut rgb = RgbaToRgb::new(&mut zlib, expected_rgba);
    (page.write_rgba)(&mut rgb).map_err(|error| error.with_context("write PDF page pixels"))?;
    rgb.finish()
        .map_err(|error| FormatError::encoding("finish PDF image stream", error))?;
    zlib.try_finish()
        .map_err(|error| FormatError::encoding("finish PDF image stream", error))?;
    let compressed_len = zlib.total_out();
    zlib.finish()
        .map_err(|error| FormatError::encoding("finalize PDF image stream", error))?
        .flush()
        .map_err(|error| FormatError::encoding("flush PDF image stream", error))?;
    Ok(compressed_len)
}

/// Writes an RGBA stream to the zlib encoder as RGB, compositing alpha over a
/// white background in linear light and batching output writes to reduce
/// syscall / zlib framing overhead.
struct RgbaToRgb<'a, W: Write> {
    inner: &'a mut W,
    pending: [u8; 4],
    pending_len: usize,
    rgb_buffer: Vec<u8>,
    rgba_bytes: u64,
    expected_rgba: u64,
}

#[inline]
fn composite_rgba_over_white_linear(red: u8, green: u8, blue: u8, alpha: u8) -> [u8; 3] {
    if alpha == 255 {
        return [red, green, blue];
    }
    if alpha == 0 {
        return [255, 255, 255];
    }
    let a = f64::from(alpha) / 255.0;
    let inv = 1.0 - a;
    [
        linear_to_srgb(srgb_to_linear(red) * a + inv),
        linear_to_srgb(srgb_to_linear(green) * a + inv),
        linear_to_srgb(srgb_to_linear(blue) * a + inv),
    ]
}

impl<W: Write> RgbaToRgb<'_, W> {
    fn new(inner: &mut W, expected_rgba: u64) -> RgbaToRgb<'_, W> {
        RgbaToRgb {
            inner,
            pending: [0; 4],
            pending_len: 0,
            rgb_buffer: Vec::with_capacity(PDF_RGB_BUFFER_CAPACITY),
            rgba_bytes: 0,
            expected_rgba,
        }
    }

    fn flush_rgb_buffer(&mut self) -> std::io::Result<()> {
        if !self.rgb_buffer.is_empty() {
            self.inner.write_all(&self.rgb_buffer)?;
            self.rgb_buffer.clear();
        }
        Ok(())
    }

    fn push_rgba_pixel(&mut self, pixel: [u8; 4]) -> std::io::Result<()> {
        let rgb = composite_rgba_over_white_linear(pixel[0], pixel[1], pixel[2], pixel[3]);
        self.rgb_buffer.extend_from_slice(&rgb);
        if self.rgb_buffer.len() >= PDF_RGB_BUFFER_CAPACITY {
            self.flush_rgb_buffer()?;
        }
        Ok(())
    }

    fn finish(mut self) -> std::io::Result<()> {
        if self.pending_len != 0 || self.rgba_bytes != self.expected_rgba {
            return Err(std::io::Error::new(
                std::io::ErrorKind::InvalidData,
                "PDF page pixel stream ended mid-pixel",
            ));
        }
        self.flush_rgb_buffer()
    }
}

impl<W: Write> Write for RgbaToRgb<'_, W> {
    fn write(&mut self, bytes: &[u8]) -> std::io::Result<usize> {
        let mut cursor = bytes;
        if self.pending_len > 0 {
            let needed = 4 - self.pending_len;
            let take = needed.min(cursor.len());
            self.pending[self.pending_len..self.pending_len + take]
                .copy_from_slice(&cursor[..take]);
            self.pending_len += take;
            cursor = &cursor[take..];
            if self.pending_len == 4 {
                let pixel = self.pending;
                self.pending_len = 0;
                self.push_rgba_pixel(pixel)?;
            }
        }
        let chunks = cursor.chunks_exact(4);
        let remainder = chunks.remainder();
        for chunk in chunks {
            self.push_rgba_pixel([chunk[0], chunk[1], chunk[2], chunk[3]])?;
        }
        if !remainder.is_empty() {
            self.pending[..remainder.len()].copy_from_slice(remainder);
            self.pending_len = remainder.len();
        }
        self.rgba_bytes = self.rgba_bytes.saturating_add(bytes.len() as u64);
        Ok(bytes.len())
    }

    fn flush(&mut self) -> std::io::Result<()> {
        self.flush_rgb_buffer()?;
        self.inner.flush()
    }
}

fn write_counted(writer: &mut impl Write, position: &mut u64, bytes: &[u8]) -> FormatResult<()> {
    writer
        .write_all(bytes)
        .map_err(|error| FormatError::io("write PDF", error))?;
    *position = position
        .checked_add(bytes.len() as u64)
        .ok_or_else(|| FormatError::invalid_input("PDF output size overflows this platform"))?;
    Ok(())
}

#[cfg(test)]
mod tests {
    use std::fs;

    use image::{Rgba, RgbaImage};
    use tempfile::tempdir;

    use super::*;

    #[test]
    fn streamed_pdf_contains_lossless_image_and_valid_xref() {
        let directory = tempdir().expect("temporary directory");
        let path = directory.path().join("result.pdf");
        let image = RgbaImage::from_pixel(3, 2, Rgba([10, 20, 30, 255]));

        multipage_pdf_stream(1, &path, "A (test)", |_| {
            Ok(PdfPageSource {
                width: image.width(),
                height: image.height(),
                write_rgba: {
                    let data = image.clone();
                    Box::new(move |writer| {
                        writer
                            .write_all(data.as_raw())
                            .map_err(|error| FormatError::io("write PDF page pixels", error))
                    })
                },
            })
        })
        .expect("PDF generation should succeed");

        let bytes = fs::read(path).expect("generated PDF should be readable");
        assert!(bytes.starts_with(b"%PDF-1.4"));
        assert!(bytes
            .windows(b"/Subtype /Image".len())
            .any(|w| w == b"/Subtype /Image"));
        assert!(bytes.ends_with(b"%%EOF\n"));
    }

    #[test]
    fn streamed_multipage_pdf_writes_every_page() {
        let directory = tempdir().expect("temporary directory");
        let path = directory.path().join("pages.pdf");
        let pages: Vec<RgbaImage> = vec![
            RgbaImage::from_pixel(2, 2, Rgba([255, 0, 0, 255])),
            RgbaImage::from_pixel(2, 3, Rgba([0, 0, 255, 255])),
        ];

        multipage_pdf_stream(pages.len(), &path, "Pages", {
            let pages = pages.clone();
            move |index| {
                let page = &pages[index];
                Ok(PdfPageSource {
                    width: page.width(),
                    height: page.height(),
                    write_rgba: {
                        let data = page.clone();
                        Box::new(move |writer| {
                            writer
                                .write_all(data.as_raw())
                                .map_err(|error| FormatError::io("write PDF page pixels", error))
                        })
                    },
                })
            }
        })
        .expect("PDF generation should succeed");

        let bytes = fs::read(path).expect("generated PDF");
        let text = String::from_utf8_lossy(&bytes);
        assert!(text.contains("/Count 2"));
    }

    #[test]
    fn pdf_rejects_empty_page_list() {
        let directory = tempdir().expect("temporary directory");
        let error = multipage_pdf_stream(
            0,
            &directory.path().join("empty.pdf"),
            "Empty",
            |_| unreachable!(),
        )
        .expect_err("empty PDF should be rejected");

        assert!(error.to_string().contains("without pages"));
    }

    #[test]
    fn rgba_to_rgb_composites_alpha_over_white_in_linear_light() {
        let mut out = Vec::new();
        let mut adapter = RgbaToRgb::new(&mut out, 12);
        // Feed across unaligned write boundaries to exercise pending buffer handling.
        let rgba: [u8; 12] = [
            0, 0, 0, 128, // 50% black over white -> linear 0.498 -> sRGB ~188 (not gamma 127)
            10, 20, 30, 255, // opaque pass-through
            40, 50, 60, 0, // fully transparent -> white
        ];
        adapter.write_all(&rgba[..2]).expect("first partial write");
        adapter
            .write_all(&rgba[2..7])
            .expect("second partial write");
        adapter.write_all(&rgba[7..]).expect("final write");
        adapter.finish().expect("finish RGB stream");

        assert_eq!(out.len(), 9);
        assert!(
            (186..=190).contains(&out[0]) && out[0] == out[1] && out[1] == out[2],
            "50% alpha black over white must composite in linear light (~188), got {:?}",
            &out[..3]
        );
        assert_eq!(&out[3..6], &[10, 20, 30]);
        assert_eq!(&out[6..9], &[255, 255, 255]);
    }
}
